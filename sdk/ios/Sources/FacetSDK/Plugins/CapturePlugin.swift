import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func capturePlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .capture, handlers: [
            "getScreenshot": { request, rawData, sdkVersion in
                return try encode(tag: request.tag, result: makeScreenshot())
            },
            "getHierarchySnapshot": { request, rawData, sdkVersion in
                return try encode(tag: request.tag, result: makeHierarchySnapshot())
            },
            "getViewDetail": { request, rawData, sdkVersion in
                return try encode(tag: request.tag, result: handleGetViewDetail(params: requestParams(from: rawData)))
            },
            "getViewScreenshots": { request, rawData, sdkVersion in
                return try makeViewScreenshotsDispatch(request: request, rawData: rawData).response
            },
        ])
    }
}

extension RequestHandler {
    static func dispatchViewScreenshots(request: WsRequest, rawData: Data, plugins: NativeRequestPlugins = .standard) -> (response: Data, events: [ViewScreenshotEventPayload]) {
        if let error = plugins.rejection(for: request) { return (response: error, events: []) }
        gateIfNeeded(method: request.method, plugins: plugins)
        do {
            return try makeViewScreenshotsDispatch(request: request, rawData: rawData)
        } catch {
            return (
                response: (try? encodeError(tag: request.tag, code: "E_HANDLER", message: error.localizedDescription)) ?? Data(),
                events: []
            )
        }
    }

    static func makeViewScreenshotsDispatch(request: WsRequest, rawData: Data) throws -> (response: Data, events: [ViewScreenshotEventPayload]) {
        let events = handleGetViewScreenshots(params: requestParams(from: rawData))
        return (
            response: try encode(tag: request.tag, result: GetViewScreenshotsResult(accepted: true, totalCount: events.count)),
            events: events
        )
    }

    static func makeScreenshot() -> GetScreenshotResult {
        #if canImport(UIKit)
        return runOnMain {
            let windows = activeWindows()
            // SDK 只能渲染本进程 UIWindow，语义上是 app-plane crop，不是整机截图。
            // 旧实现用 UIScreen.bounds 建整屏画布，却把每个 window 都画在 (0,0)：
            // Stage Manager 下得到“整屏尺寸 + 左上角窗口内容 + 其余透明”的伪整屏图，
            // 而 hierarchy 已按 windowScreenFrame 平移到真实屏幕位置，叠框必然错位。
            // 返回 key window 尺寸的 app-local crop；Web/server 已能用 root frame 把 crop
            // 放回 windowScreenFrame，同时区域裁剪也能以 root origin 为基准换算。
            let bounds = appScreenshotBounds(windows: windows, fallback: UIScreen.main.bounds)
            let renderer = UIGraphicsImageRenderer(bounds: bounds)
            let image = renderer.image { _ in
                for window in windows {
                    #if canImport(AVFoundation) && canImport(ObjectiveC)
                    let drew = VideoLayerFramePatcher.withPatchedVideoLayers(in: window) { afterScreenUpdates in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
                    }
                    if !drew, let context = UIGraphicsGetCurrentContext() {
                        window.layer.render(in: context)
                    }
                    #else
                    if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false),
                       let context = UIGraphicsGetCurrentContext() {
                        window.layer.render(in: context)
                    }
                    #endif
                }
            }
            let data = image.pngData() ?? Data()
            return GetScreenshotResult(
                base64: data.base64EncodedString(),
                width: Double(image.size.width * image.scale),
                height: Double(image.size.height * image.scale),
                format: "png"
            )
        }
        #else
        return GetScreenshotResult(base64: "", width: 0, height: 0, format: "png")
        #endif
    }

    static func makeHierarchySnapshot() -> HierarchySnapshotResult {
        #if canImport(UIKit)
        return runOnMain {
            let state = facetSnapshotAppState()
            return HierarchySnapshotResult(
                appInfo: HierarchyAppInfo(
                    deviceType: "ios",
                    screenScale: Double(UIScreen.main.scale),
                    appState: state,
                    appStateContext: facetSnapshotAppStateContext(legacyState: state)
                ),
                displayItems: activeWindows().compactMap { displayItem(forLayer: $0.layer, depth: 0) },
                windowScreenFrame: keyWindowScreenFrame(),
                sceneActivationState: keyWindowSceneActivationState()
            )
        }
        #else
        return HierarchySnapshotResult(
            appInfo: HierarchyAppInfo(
                deviceType: "ios",
                screenScale: 1,
                appState: nil,
                appStateContext: facetSnapshotAppStateContext(legacyState: nil)
            ),
            displayItems: []
        )
        #endif
    }

    static func handleGetViewDetail(params: [String: Any]) -> ViewDetailResult {
        #if canImport(UIKit)
        return runOnMain {
            guard let targetOid = selectOid(from: params) else {
                return ViewDetailResult(view: nil)
            }
            return ViewDetailResult(view: detailDisplayItem(oid: targetOid))
        }
        #else
        return ViewDetailResult(view: nil)
        #endif
    }

    static func handleGetViewScreenshots(params: [String: Any]) -> [ViewScreenshotEventPayload] {
        #if canImport(UIKit)
        return runOnMain {
            let tasks = screenshotTasks(from: params)
            let targetOids = screenshotOids(from: params)
            let views = targetOids.compactMap { oid in findView(oid: oid).map { (oid, $0) } }
            let total = views.count * tasks.count
            var events: [ViewScreenshotEventPayload] = []
            for (oid, view) in views {
                for task in tasks {
                    guard let shot = renderViewScreenshot(view: view, task: task) else { continue }
                    events.append(ViewScreenshotEventPayload(
                        oid: oid,
                        task: task,
                        base64: shot.base64,
                        width: shot.width,
                        height: shot.height,
                        format: "png",
                        index: events.count,
                        totalCount: total
                    ))
                }
            }
            EventStore.shared.record("facet.viewScreenshots.generated", params: ["requested": targetOids.count, "events": events.count])
            return events
        }
        #else
        return []
        #endif
    }
}
