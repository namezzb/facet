import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Shared routing/encoding boundary for local and remote transport adapters.
/// Domain handlers are declared by the native plugins under Plugins/.
enum RequestHandler {

    /// Dispatch a decoded request to the appropriate handler.
    /// Returns either a success response Data or an error response Data.
    static func dispatch(
        request: WsRequest,
        rawData: Data,
        sdkVersion: Int,
        performAlertGate: Bool = true,
        plugins: NativeRequestPlugins = .standard
    ) -> Data {
        if let error = plugins.rejection(for: request) { return error }
        // 188 §4.5 L2 — 请求闸门：会被弹层干扰的方法执行前先处置一次。
        // 与 device plane 同语义；规则集为空时短路，不碰视图树。
        if performAlertGate {
            gateIfNeeded(method: request.method, plugins: plugins)
        }

        do {
            return try plugins.dispatch(request: request, rawData: rawData, sdkVersion: sdkVersion)
        } catch {
            return (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription))
                ?? Data()
        }
    }

    /// Returns true if the method is handled by RequestHandler (i.e., not LiveView).
    static func isHandled(_ method: String) -> Bool { NativeRequestPlugins.standard.handles(method) }

    // MARK: - Encoding helpers

    static func encode<Result: Encodable>(tag: Int, result: Result) throws -> Data {
        try MessageCodec.encodeResponse(tag: tag, result: result)
    }

    static func encodeError(tag: Int, code: String, message: String) throws -> Data {
        try MessageCodec.encodeError(tag: tag, code: code, message: message)
    }

    static func uint64Param(_ value: Any?) -> UInt64? {
        if let number = value as? NSNumber { return number.uint64Value }
        if let value = value as? UInt64 { return value }
        if let value = value as? Int, value >= 0 { return UInt64(value) }
        return nil
    }

    /// JSONSerialization 把 boolean 与 number 都桥成 NSNumber；普通 `as? Bool` 会把数字 0/1
    /// 也吞进去。wire 只接受真正的 JSON boolean，和 Android/server 的严格校验保持一致。
    static func strictBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    // MARK: - Device Plugin

    static func encodeDict(tag: Int, dict: [String: Any]) throws -> Data {
        let envelope: [String: Any] = ["type": "response", "tag": tag, "result": dict]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

}
