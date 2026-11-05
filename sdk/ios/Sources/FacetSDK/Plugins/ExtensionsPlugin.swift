import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func extensionsPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .extensions, handlers: [
            "devicePluginListCapabilities": { request, rawData, sdkVersion in
                return try encodeDict(tag: request.tag, dict: [
                    "capabilities": DevicePluginRuntime.shared.listCapabilities()
                ])
            },
            "devicePluginInvoke": { request, rawData, sdkVersion in
                return handleDevicePluginInvoke(tag: request.tag, params: requestParams(from: rawData))
            },
            "devicePluginCancel": { request, rawData, sdkVersion in
                return handleDevicePluginCancel(tag: request.tag, params: requestParams(from: rawData))
            },
            "devicePluginSubscribe": { request, rawData, sdkVersion in
                return handleDevicePluginSubscribe(tag: request.tag, params: requestParams(from: rawData))
            },
            "devicePluginUnsubscribe": { request, rawData, sdkVersion in
                return handleDevicePluginUnsubscribe(tag: request.tag, params: requestParams(from: rawData))
            },
        ])
    }
}

extension RequestHandler {
    static func devicePluginInvokeResultValue(from result: [String: Any]) -> Any {
        return result["data"] ?? result["result"] ?? result
    }

    static func handleDevicePluginInvoke(tag: Int, params: [String: Any]) -> Data {
        let capabilityId = params["capabilityId"] as? String ?? ""
        let method = params["method"] as? String ?? ""
        let payload = params["payload"] as? [String: Any] ?? [:]
        let requestId = params["requestId"] as? String ?? ""
        let timeoutMs = params["timeoutMs"] as? Int ?? 0

        let version = DevicePluginRuntime.shared.capabilityVersion(for: capabilityId) ?? "unknown"

        do {
            let result = try DevicePluginRuntime.shared.invoke(
                capabilityId: capabilityId, method: method, payload: payload,
                requestId: requestId, timeoutMs: timeoutMs)
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": result["capabilityVersion"] as? String ?? version,
                "result": devicePluginInvokeResultValue(from: result),
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch let error as DevicePluginError {
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": version,
                "error": ["code": error.code, "message": error.localizedDescription, "retryable": error.code == "E_TIMEOUT"] as [String: Any],
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch {
            let body: [String: Any] = [
                "requestId": requestId,
                "capabilityId": capabilityId,
                "capabilityVersion": version,
                "error": ["code": "E_INVOKE_FAILED", "message": error.localizedDescription, "retryable": false] as [String: Any],
            ]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        }
    }

    static func handleDevicePluginCancel(tag: Int, params: [String: Any]) -> Data {
        let requestId = params["requestId"] as? String ?? ""
        DevicePluginRuntime.shared.cancelInvocation(requestId: requestId)
        let body: [String: Any] = ["ok": true, "requestId": requestId]
        return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
    }

    static func handleDevicePluginSubscribe(tag: Int, params: [String: Any]) -> Data {
        let capabilityId = params["capabilityId"] as? String ?? ""
        let events = params["events"] as? [String] ?? []
        do {
            let subscriptionId = try DevicePluginRuntime.shared.subscribe(capabilityId: capabilityId, events: events)
            let body: [String: Any] = ["subscriptionId": subscriptionId]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch let error as DevicePluginError {
            let body: [String: Any] = ["error": ["code": error.code, "message": error.localizedDescription]]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        } catch {
            let body: [String: Any] = ["error": ["code": "E_SUBSCRIBE_FAILED", "message": error.localizedDescription]]
            return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
        }
    }

    static func handleDevicePluginUnsubscribe(tag: Int, params: [String: Any]) -> Data {
        let subscriptionId = params["subscriptionId"] as? String ?? ""
        DevicePluginRuntime.shared.unsubscribe(subscriptionId: subscriptionId)
        let body: [String: Any] = ["ok": true]
        return (try? JSONSerialization.data(withJSONObject: ["type": "response", "tag": tag, "result": body])) ?? Data()
    }
}
