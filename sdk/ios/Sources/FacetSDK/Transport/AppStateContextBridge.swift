import Foundation
#if canImport(UIKit)
import UIKit
#endif

func facetSnapshotAppStateContext(legacyState: String?) -> [String: JSONValue] {
    let selector = NSSelectorFromString("snapshotAppState")
    let appState: [String: JSONValue]
    if let recorderClass = NSClassFromString("YHFacetRouteRecorder"),
       recorderClass.responds(to: selector),
       let result = (recorderClass as AnyObject).perform(selector)?.takeUnretainedValue() as? [String: Any] {
        appState = result.mapValues { JSONValue($0) }
    } else {
        appState = [
            "lifecycle": .object([
                "phase": .string(legacyState == "background" ? "background" : "foreground"),
                "sinceMs": .number(0)
            ])
        ]
    }
    return addingTopViewControllerHint(appState, topViewController: currentTopViewControllerName())
}

func addingTopViewControllerHint(
    _ appState: [String: JSONValue],
    topViewController: String?
) -> [String: JSONValue] {
    guard let normalized = topViewController?.trimmingCharacters(in: .whitespacesAndNewlines),
          !normalized.isEmpty else { return appState }
    var result = appState
    var hints: [String: JSONValue]
    if case .object(let existing)? = result["businessStateHints"] {
        hints = existing
    } else {
        hints = [:]
    }
    if case .string(let existing)? = hints["topViewController"], !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return result
    }
    hints["topViewController"] = .string(normalized)
    result["businessStateHints"] = .object(hints)
    return result
}

private func currentTopViewControllerName() -> String? {
    #if canImport(UIKit)
    let resolve: () -> String? = {
        let windows = activeWindows()
        guard let root = (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController,
              let top = visibleViewController(from: root) else { return nil }
        return String(describing: type(of: top))
    }
    return Thread.isMainThread ? resolve() : DispatchQueue.main.sync(execute: resolve)
    #else
    return nil
    #endif
}

#if canImport(UIKit)
private func visibleViewController(from controller: UIViewController?) -> UIViewController? {
    guard let controller else { return nil }
    if let presented = controller.presentedViewController, !presented.isBeingDismissed {
        return visibleViewController(from: presented)
    }
    if let navigation = controller as? UINavigationController {
        return visibleViewController(from: navigation.visibleViewController ?? navigation.topViewController)
    }
    if let tab = controller as? UITabBarController {
        return visibleViewController(from: tab.selectedViewController)
    }
    if let split = controller as? UISplitViewController {
        return visibleViewController(from: split.viewControllers.last)
    }
    if let visibleChild = controller.children.last(where: { $0.isViewLoaded && $0.view.window != nil }) {
        return visibleViewController(from: visibleChild)
    }
    return controller
}
#endif
