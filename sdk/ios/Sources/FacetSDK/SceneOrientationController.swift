import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum RequestedSceneOrientation: String, Equatable {
    case portrait
    case landscape

    static func parse(_ value: Any?) -> RequestedSceneOrientation? {
        guard let raw = value as? String else { return nil }
        return RequestedSceneOrientation(rawValue: raw.lowercased())
    }

    #if canImport(UIKit)
    @available(iOS 16.0, *)
    var interfaceOrientations: UIInterfaceOrientationMask {
        switch self {
        case .portrait: return .portrait
        case .landscape: return .landscape
        }
    }
    #endif
}

enum SceneOrientationController {
    static func request(_ orientation: RequestedSceneOrientation) -> SetOrientationResult {
        #if canImport(UIKit)
        return runOnMain {
            guard #available(iOS 16.0, *) else {
                return SetOrientationResult(
                    ok: false,
                    orientation: orientation.rawValue,
                    error: "App SDK scene rotation requires iOS 16 or newer"
                )
            }

            let windows = activeWindows()
            guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
                  let scene = window.windowScene else {
                return SetOrientationResult(
                    ok: false,
                    orientation: orientation.rawValue,
                    error: "No foreground UIWindowScene is available"
                )
            }

            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            let preferences = UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: orientation.interfaceOrientations
            )
            scene.requestGeometryUpdate(preferences) { error in
                EventStore.shared.record("facet.orientation.failed", params: [
                    "orientation": orientation.rawValue,
                    "error": error.localizedDescription,
                ])
            }
            EventStore.shared.record("facet.orientation.requested", params: [
                "orientation": orientation.rawValue,
            ])
            return SetOrientationResult(ok: true, orientation: orientation.rawValue, error: nil)
        }
        #else
        return SetOrientationResult(
            ok: false,
            orientation: orientation.rawValue,
            error: "UIKit is unavailable"
        )
        #endif
    }
}
