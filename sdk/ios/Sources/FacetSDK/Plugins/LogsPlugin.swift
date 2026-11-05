import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func logsPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .logs, handlers: [
            "setConsoleCapture": { request, rawData, sdkVersion in
                let enabled = (requestParams(from: rawData)["enabled"] as? Bool) ?? false
                return try encode(tag: request.tag, result: ConsoleCapture.shared.setEnabled(enabled))
            },
            "readConsoleLogs": { request, rawData, sdkVersion in
                let params = requestParams(from: rawData)
                let afterSequence = uint64Param(params["afterSequence"]) ?? 0
                let limit = min(max((params["limit"] as? Int) ?? 200, 1), 1_000)
                return try encode(
                    tag: request.tag,
                    result: ConsoleCapture.shared.read(afterSequence: afterSequence, limit: limit)
                )
            },
        ])
    }
}

extension RequestHandler {
    static func dispatchConsoleLogRead(
        request: WsRequest,
        rawData: Data,
        plugins: NativeRequestPlugins = .standard,
        completion: @escaping (Data) -> Void
    ) {
        if let error = plugins.rejection(for: request) { completion(error); return }
        let params = requestParams(from: rawData)
        let afterSequence = uint64Param(params["afterSequence"]) ?? 0
        let limit = min(max((params["limit"] as? Int) ?? 200, 1), 1_000)
        let waitMs = min(max((params["waitMs"] as? Int) ?? 0, 0), 2_000)
        ConsoleCapture.shared.read(
            afterSequence: afterSequence,
            limit: limit,
            waitMs: waitMs
        ) { result in
            do {
                completion(try encode(tag: request.tag, result: result))
            } catch {
                completion(
                    (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription))
                        ?? Data()
                )
            }
        }
    }
}
