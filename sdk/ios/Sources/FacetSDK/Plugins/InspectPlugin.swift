import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func inspectPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .inspect, handlers: [
            "selectView": { request, rawData, sdkVersion in
                let params = requestParams(from: rawData)
                let result = handleSelectView(params: params)
                EventStore.shared.record("facet.selectView", params: [
                    "success": result.ok,
                    "cleared": result.cleared ?? false,
                    "runtimeId": result.selected?.runtimeId ?? "",
                    "oid": result.selected?.oid ?? 0
                ])
                return try encode(tag: request.tag, result: result)
            },
        ])
    }
}

extension RequestHandler {
    static func handleSelectView(params: [String: Any]) -> SelectViewResult {
        #if canImport(UIKit)
        return runOnMain {
            let targetOid = selectOid(from: params)
            if params["clear"] as? Bool == true {
                clearSelectHighlights(oid: targetOid)
                return SelectViewResult(ok: true, cleared: true)
            }

            guard let targetOid else {
                return SelectViewResult(ok: false, error: "runtimeId or oid required")
            }
            guard let view = findView(oid: targetOid) else {
                return SelectViewResult(ok: false, error: "view not found")
            }

            highlight(view: view, durationMs: selectDurationMs(from: params))
            let frame = view.convert(view.bounds, to: nil)
            return SelectViewResult(
                ok: true,
                selected: SelectedViewIdentity(
                    runtimeId: runtimeId(view),
                    oid: objectOid(view),
                    className: String(describing: type(of: view)),
                    frame: rectPayload(frame)
                )
            )
        }
        #else
        return SelectViewResult(ok: false, error: "UIKit unavailable")
        #endif
    }
}
