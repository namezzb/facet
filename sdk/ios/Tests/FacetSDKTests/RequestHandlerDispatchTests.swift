import XCTest
@testable import FacetSDK

final class RequestHandlerDispatchTests: XCTestCase {
    func testViewScreenshotDispatchBuildsResponseAndEventsFromOneResult() throws {
        let rawData = Data("""
        {"type":"request","method":"getViewScreenshots","tag":29,"params":{"oids":[123],"tasks":["original"]}}
        """.utf8)
        let request = try MessageCodec.decodeRequest(rawData)

        let dispatch = RequestHandler.dispatchViewScreenshots(request: request, rawData: rawData)
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: dispatch.response) as? [String: Any])
        let result = try XCTUnwrap(envelope["result"] as? [String: Any])

        XCTAssertEqual(envelope["tag"] as? Int, 29)
        XCTAssertEqual(result["accepted"] as? Bool, true)
        XCTAssertEqual(result["totalCount"] as? Int, dispatch.events.count)
    }

    func testSharedDispatcherHandlesAPlainLocalRequest() throws {
        let rawData = Data("""
        {"type":"request","method":"rawCommand","tag":30,"params":{"command":"status"}}
        """.utf8)
        let request = try MessageCodec.decodeRequest(rawData)

        let response = RequestHandler.dispatch(request: request, rawData: rawData, sdkVersion: 9)
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try XCTUnwrap(envelope["result"] as? [String: Any])

        XCTAssertEqual(envelope["tag"] as? Int, 30)
        XCTAssertEqual(result["command"] as? String, "status")
    }

    func testSharedHandlerInventoryIncludesAlertWatcherRequests() {
        XCTAssertTrue(RequestHandler.isHandled("getAlertWatcher"))
        XCTAssertTrue(RequestHandler.isHandled("setAlertWatcher"))
        XCTAssertTrue(RequestHandler.isHandled("handleAlertWatcher"))
    }

    func testSharedDispatcherHandlesScreenCaptureBypassGetAndSet() throws {
        let source = "request-handler-test"
        ScreenCaptureBypassController.setRequested(true)
        ScreenCaptureBypassController.reportConnection(source: source, connected: true)
        defer {
            ScreenCaptureBypassController.reportConnection(source: source, connected: false)
            ScreenCaptureBypassController.setRequested(true)
        }

        let getData = Data("""
        {"type":"request","method":"getWindowSecureBypass","tag":31,"params":{}}
        """.utf8)
        let getResponse = RequestHandler.dispatch(
            request: try MessageCodec.decodeRequest(getData),
            rawData: getData,
            sdkVersion: 1
        )
        let getEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: getResponse) as? [String: Any])
        let getResult = try XCTUnwrap(getEnvelope["result"] as? [String: Any])
        XCTAssertEqual(getResult["enabled"] as? Bool, true)

        let setData = Data("""
        {"type":"request","method":"setWindowSecureBypass","tag":32,"params":{"enabled":false}}
        """.utf8)
        let setResponse = RequestHandler.dispatch(
            request: try MessageCodec.decodeRequest(setData),
            rawData: setData,
            sdkVersion: 1
        )
        let setEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: setResponse) as? [String: Any])
        let setResult = try XCTUnwrap(setEnvelope["result"] as? [String: Any])
        XCTAssertEqual(setResult["enabled"] as? Bool, false)
    }

    func testScreenCaptureBypassRejectsNumericEnabled() throws {
        let data = Data("""
        {"type":"request","method":"setWindowSecureBypass","tag":33,"params":{"enabled":1}}
        """.utf8)
        let response = RequestHandler.dispatch(
            request: try MessageCodec.decodeRequest(data),
            rawData: data,
            sdkVersion: 1
        )
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let error = try XCTUnwrap(envelope["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "E_WINDOW_SECURE_BYPASS_BAD_CONFIG")
    }
}
