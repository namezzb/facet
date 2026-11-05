import Foundation

/// Static native plugins selected at SDK startup; hook changes require a fresh App process.
public enum FacetBuiltinPlugin: String, CaseIterable, Sendable {
    case identity, capture, input, inspect, events, logs, debug, extensions, media, webview, frameworks
}

struct NativeRequestPlugin {
    typealias Handler = (WsRequest, Data, Int) throws -> Data
    let id: FacetBuiltinPlugin
    let handlers: [String: Handler]
}

/// Only composition, routing and diagnostics live here. Implementations belong to the plugins.
final class NativeRequestPlugins {
    static let standard = NativeRequestPlugins(enabled: Set(FacetBuiltinPlugin.allCases))
    let enabled: Set<FacetBuiltinPlugin>
    private let handlers: [String: NativeRequestPlugin.Handler]
    private let owners: [String: FacetBuiltinPlugin]

    init(enabled: Set<FacetBuiltinPlugin>) {
        self.enabled = enabled.union([.identity])
        let plugins = [RequestHandler.identityPlugin(), RequestHandler.capturePlugin(), RequestHandler.inputPlugin(),
                       RequestHandler.inspectPlugin(), RequestHandler.eventsPlugin(), RequestHandler.logsPlugin(),
                       RequestHandler.debugPlugin(), RequestHandler.extensionsPlugin()]
        var handlers: [String: NativeRequestPlugin.Handler] = [:]
        var owners: [String: FacetBuiltinPlugin] = [:]
        for plugin in plugins {
            for (method, handler) in plugin.handlers {
                precondition(owners[method] == nil, "Duplicate native method: \(method)")
                owners[method] = plugin.id
                if self.enabled.contains(plugin.id) { handlers[method] = handler }
            }
        }
        // Session-bound media/collector callbacks stay in the transport adapter for now.
        for method in ["startLiveView", "stopLiveView", "requestKeyframe", "updateLiveView"] { owners[method] = .media }
        owners["hitTestAndHighlightAtPoint"] = .inspect
        owners["getBuiltinPlugins"] = .identity
        self.handlers = handlers
        self.owners = owners
    }

    func handles(_ method: String) -> Bool { handlers[method] != nil || method == "getBuiltinPlugins" }

    func rejection(for request: WsRequest) -> Data? {
        guard let owner = owners[request.method] else { return nil }
        guard !enabled.contains(owner) else { return nil }
        return try? MessageCodec.encodeError(tag: request.tag, code: "E_PLUGIN_DISABLED", message: "Native plugin \(owner.rawValue) is disabled")
    }

    func dispatch(request: WsRequest, rawData: Data, sdkVersion: Int) throws -> Data {
        if let error = rejection(for: request) { return error }
        if request.method == "getBuiltinPlugins" {
            let rows: [[String: Any]] = FacetBuiltinPlugin.allCases.map { id in
                ["id": id.rawValue, "enabled": enabled.contains(id), "lifecycle": "app-restart",
                 "methods": owners.filter { $0.value == id }.map(\.key).sorted()]
            }
            return try JSONSerialization.data(withJSONObject: ["type": "response", "tag": request.tag, "result": ["plugins": rows]])
        }
        guard let handler = handlers[request.method] else {
            return try MessageCodec.encodeError(tag: request.tag, code: "E_UNKNOWN_METHOD", message: "unknown method: \(request.method)")
        }
        return try handler(request, rawData, sdkVersion)
    }
}
