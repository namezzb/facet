import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func inputPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .input, handlers: [
            "inputCommand": { request, rawData, sdkVersion in
                return try encode(tag: request.tag, result: handleInputCommand(rawData))
            },
            "setOrientation": { request, rawData, sdkVersion in
                let params = requestParams(from: rawData)
                guard let orientation = RequestedSceneOrientation.parse(params["orientation"]) else {
                    return try encodeError(
                        tag: request.tag,
                        code: "E_BAD_ORIENTATION",
                        message: "orientation must be portrait or landscape"
                    )
                }
                return try encode(tag: request.tag, result: SceneOrientationController.request(orientation))
            },
        ])
    }
}

extension RequestHandler {
    static func handleInputCommand(_ data: Data) -> InputCommandResult {
        #if canImport(UIKit)
        return runOnMain {
            guard
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let params = root["params"] as? [String: Any],
                let command = params["command"] as? [String: Any],
                let kind = command["kind"] as? String
            else {
                return InputCommandResult(success: false, guardPassed: false)
            }
            let expectedRuntimeId = params["expectedRuntimeId"] as? String
            let result = performInputCommand(kind: kind, command: command, expectedRuntimeId: expectedRuntimeId)
            if result.success {
                // 与 WebSocketServer 那条入口保持一致：漏掉这里的话，走本路径的输入
                // 仍会无视 sources 配置照画，用户拖动依旧重复。
                let source = params["source"] as? String ?? "agent"
                showTouchVisualizer(kind: kind, command: command, source: source)
            }
            EventStore.shared.record("facet.input.\(kind)", params: [
                "success": result.success,
                "guardPassed": result.guardPassed ?? false,
                "gotRuntimeId": result.got?.runtimeId ?? "",
                "gotClassName": result.got?.className ?? ""
            ])
            return result
        }
        #else
        return InputCommandResult(success: false, guardPassed: false)
        #endif
    }
}
