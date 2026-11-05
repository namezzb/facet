import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func eventsPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .events, handlers: [
            "getEvents": { request, rawData, sdkVersion in
                let params = requestParams(from: rawData)
                return try encode(tag: request.tag, result: EventsResult(events: EventStore.shared.list(sinceEventId: params["sinceEventId"] as? String)))
            },
        ])
    }
}
