import XCTest
@testable import FacetSDK
#if canImport(UIKit)
import UIKit
#endif

final class MessageCodecTests: XCTestCase {
    func testDecodeRequestAndEncodeResponse() throws {
        let request = try MessageCodec.decodeRequest(Data("""
        {"type":"request","method":"getDeviceInfo","tag":7}
        """.utf8))

        XCTAssertEqual(request, WsRequest(type: "request", method: "getDeviceInfo", tag: 7))

        let response = try MessageCodec.encodeResponse(
            tag: request.tag,
            result: GetDeviceInfoResult(
                deviceType: "ios",
                deviceModel: "iPhone 13",
                deviceName: "Rocky's iPhone",
                modelIdentifier: "iPhone14,5",
                osVersion: "18.0",
                appBundleId: "com.facet.demo.video",
                appVersion: "1",
                appBuildId: "59340084",
                screenWidth: 393,
                screenHeight: 852,
                screenScale: 3,
                sdkVersion: 1,
                applicationDeviceId: "UTDID-IOS-1",
                iosWallTsMs: 1_780_524_000_000,
                interfaceOrientation: "landscapeLeft",
                applicationState: 0
            )
        )
        let json = String(decoding: response, as: UTF8.self)
        XCTAssertTrue(json.contains("\"type\":\"response\""))
        XCTAssertTrue(json.contains("\"tag\":7"))
        XCTAssertTrue(json.contains("\"deviceType\":\"ios\""))
        XCTAssertTrue(json.contains("\"deviceModel\":\"iPhone 13\""))
        XCTAssertTrue(json.contains("\"deviceName\":\"Rocky's iPhone\""))
        XCTAssertTrue(json.contains("\"modelIdentifier\":\"iPhone14,5\""))
        XCTAssertTrue(json.contains("\"applicationDeviceId\":\"UTDID-IOS-1\""))
        XCTAssertTrue(json.contains("\"appBuildId\":\"59340084\""))
        XCTAssertTrue(json.contains("\"iosWallTsMs\":1780524000000"))
        XCTAssertTrue(json.contains("\"interfaceOrientation\":\"landscapeLeft\""))
    }

    /// 回归测试:MessageCodec 曾用共享 static let JSONEncoder/JSONDecoder,
    /// 并发调用会踩坏内部可变状态触发 EXC_BAD_ACCESS(H5 抓快照场景下
    /// WebViewTreeCollector 的异步回调会脱离串行队列并发调用)。
    /// 这里从多个并发任务同时 encode/decode,确认不再共享可变实例。
    func testConcurrentEncodeDecodeDoesNotRace() {
        let iterations = 200
        let expectation = self.expectation(description: "concurrent encode/decode completes")
        expectation.expectedFulfillmentCount = iterations

        for i in 0..<iterations {
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let request = try MessageCodec.decodeRequest(Data("""
                    {"type":"request","method":"getDeviceInfo","tag":\(i)}
                    """.utf8))
                    _ = try MessageCodec.encodeResponse(tag: request.tag, result: EmptyResult())
                    _ = try MessageCodec.encodeError(tag: i, code: "E_TEST", message: "test")
                    _ = try MessageCodec.encodeEvent(event: "test", data: EmptyResult())
                } catch {
                    XCTFail("unexpected error under concurrency: \(error)")
                }
                expectation.fulfill()
            }
        }

        wait(for: [expectation], timeout: 10)
    }

    func testQualifiedTraceHostCodablePreservesRawNamesAndOmitsMissingIdentity() throws {
        let raw = "_TtCC8Fixture5Outer4Host"
        let trace = IvarTrace(hostClassName: "Host", ivarName: "label", relation: "", qualifiedHostClassName: raw)
        let encoded = try JSONEncoder().encode(trace)
        XCTAssertEqual(try JSONDecoder().decode(IvarTrace.self, from: encoded), trace)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["hostClassName"] as? String, "Host")
        XCTAssertEqual(object["qualifiedHostClassName"] as? String, raw)
        let missing = IvarTrace(hostClassName: "Host", ivarName: "label", relation: "")
        let missingData = try JSONEncoder().encode(missing)
        let missingObject = try XCTUnwrap(JSONSerialization.jsonObject(with: missingData) as? [String: Any])
        XCTAssertNil(missingObject["qualifiedHostClassName"])
        XCTAssertEqual(try JSONDecoder().decode(IvarTrace.self, from: missingData), missing)
    }

    #if canImport(UIKit)
    func testQualifiedNodeAndTraceFieldsAreFlatInHierarchyAndDetailWire() throws {
        let layer = CALayer()
        var item = try XCTUnwrap(displayItem(forLayer: layer, depth: 0))
        item.ivarTraces = [IvarTrace(hostClassName: "Host", ivarName: "layer", relation: "superlayer",
                                   qualifiedHostClassName: "_TtCC8Fixture5Outer4Host")]
        item.qualifiedHostViewController = "_TtC8Fixture10Controller"
        let detail = try json(MessageCodec.encodeResponse(tag: 1, result: ViewDetailResult(view: item)))
        let detailNode = try XCTUnwrap((detail["result"] as? NSDictionary)?["view"] as? NSDictionary)
        let snapshot = HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(deviceType: "ios", screenScale: 2, appState: "foreground"),
            displayItems: [item]
        )
        let hierarchy = try json(MessageCodec.encodeResponse(tag: 2, result: snapshot))
        let hierarchyNode = try XCTUnwrap(((hierarchy["result"] as? NSDictionary)?["displayItems"] as? [NSDictionary])?.first)
        for node in [detailNode, hierarchyNode] {
            XCTAssertEqual(node["cls"] as? String, "CALayer")
            XCTAssertEqual(node["qualifiedClassName"] as? String, NSStringFromClass(CALayer.self))
            XCTAssertEqual(node["qualifiedClassChain"] as? [String], ["CALayer", "NSObject"])
            XCTAssertEqual(node["qualifiedHostViewController"] as? String, item.qualifiedHostViewController)
            let trace = try XCTUnwrap((node["ivarTraces"] as? [NSDictionary])?.first)
            XCTAssertEqual(trace["hostClassName"] as? String, "Host")
            XCTAssertEqual(trace["qualifiedHostClassName"] as? String, item.ivarTraces?.first?.qualifiedHostClassName)
        }
        let virtual = DisplayItem.softKeyboard(frame: RectPayload(x: 0, y: 0, width: 10, height: 10), oid: -1, frameSource: .notification)
        let virtualObject = try json(JSONEncoder().encode(virtual))
        for key in ["qualifiedClassName", "qualifiedClassChain", "qualifiedHostViewController"] {
            XCTAssertNil(virtualObject[key], "虚拟节点无原生类，不能凭展示名补身份")
        }
    }

    func testHierarchyResponseBoundsComposedTreeBeforeEncoding() throws {
        var item = try XCTUnwrap(displayItem(forLayer: CALayer(), depth: 0))
        for _ in 0..<96 {
            var parent = try XCTUnwrap(displayItem(forLayer: CALayer(), depth: 0))
            parent.subitems = [item]
            item = parent
        }

        let result = HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(
                deviceType: "ios",
                screenScale: 2,
                appState: "foreground"
            ),
            displayItems: [item],
            captureDiagnostics: ["captureMode": .string("full")]
        )

        XCTAssertEqual(maxDepth(of: result.displayItems), hierarchyEncodingMaxLevels)
        XCTAssertEqual(result.captureDiagnostics?["treeDepth"], .number(Double(hierarchyEncodingMaxLevels)))
        XCTAssertEqual(result.captureDiagnostics?["treeDepthLimit"], .number(Double(hierarchyEncodingMaxLevels)))
        XCTAssertEqual(result.captureDiagnostics?["treeDepthTruncatedBranches"], .number(1))

        let encoded = expectation(description: "bounded hierarchy encodes on a small SDK worker stack")
        var encodingError: Error?
        let thread = Thread {
            do {
                _ = try MessageCodec.encodeResponse(tag: 1, result: result)
            } catch {
                encodingError = error
            }
            encoded.fulfill()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        wait(for: [encoded], timeout: 5)
        XCTAssertNil(encodingError)
    }

    /// 节点详情不走层数上限：200 层的树从 512 KB 的工作线程编码也不撞栈（编码挪到了大栈线程上）。
    func testDeepViewDetailEncodesFromSmallWorkerStack() throws {
        var item = try XCTUnwrap(displayItem(forLayer: CALayer(), depth: 0))
        for _ in 0..<199 {
            var parent = try XCTUnwrap(displayItem(forLayer: CALayer(), depth: 0))
            parent.subitems = [item]
            item = parent
        }
        let detail = ViewDetailResult(view: item)

        let encoded = expectation(description: "deep detail encodes on a small worker stack")
        var data: Data?
        var encodingError: Error?
        let thread = Thread {
            do {
                data = try MessageCodec.encodeResponse(tag: 2, result: detail)
            } catch {
                encodingError = error
            }
            encoded.fulfill()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        wait(for: [encoded], timeout: 10)
        XCTAssertNil(encodingError)
        // 字典的键序两次编码可能不同，按解析后的 JSON 比
        try XCTAssertEqual(json(XCTUnwrap(data)), json(JSONEncoder().encode(WsResponse(tag: 2, result: detail))))
    }

    func testOnlyTreePayloadsMoveToTheTreeStack() throws {
        let tree = try XCTUnwrap(displayItem(forLayer: CALayer(), depth: 0))
        XCTAssertTrue(ViewDetailResult(view: tree) is DisplayTreePayload)
        XCTAssertFalse(EmptyResult() is DisplayTreePayload)
        let event = try MessageCodec.encodeEvent(event: "detail", data: ViewDetailResult(view: tree))
        try XCTAssertEqual(json(event), json(JSONEncoder().encode(WsEventEnvelope(event: "detail", data: ViewDetailResult(view: tree)))))
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func maxDepth(of items: [DisplayItem]) -> Int {
        items.map { item in
            item.subitems.isEmpty ? 1 : 1 + maxDepth(of: item.subitems)
        }.max() ?? 0
    }
    #endif

    /// 宿主经 `Facet.setAppBuildId` 给的 CI 构建标识：空白当没给，可以清掉。
    func testAppBuildIdSetterTrimsAndClears() {
        Facet.setAppBuildId("  59340084 \n")
        XCTAssertEqual(Facet.currentAppBuildId(), "59340084")
        Facet.setAppBuildId("   ")
        XCTAssertNil(Facet.currentAppBuildId())
        Facet.setAppBuildId("1")
        Facet.setAppBuildId(nil)
        XCTAssertNil(Facet.currentAppBuildId())
    }
}
