import Foundation
#if canImport(UIKit)
import UIKit
#endif

// Existing SDK behavior is retained behind a native plugin's method table.
extension RequestHandler {
    static func identityPlugin() -> NativeRequestPlugin {
        NativeRequestPlugin(id: .identity, handlers: [
            "getDeviceInfo": { request, rawData, sdkVersion in
                return try encode(
                    tag: request.tag,
                    result: makeDeviceInfo(
                        sdkVersion: sdkVersion,
                        applicationDeviceId: Facet.currentApplicationDeviceId()
                    )
                )
            },
        ])
    }
}

extension RequestHandler {
    static func makeDeviceInfo(sdkVersion: Int, applicationDeviceId: String?) -> GetDeviceInfoResult {
        return runOnMain {
            let bundle = Bundle.main
            #if canImport(UIKit)
            let screen = UIScreen.main
            let screenScale = Double(screen.scale)
            let screenWidth = Double(screen.bounds.width)
            let screenHeight = Double(screen.bounds.height)
            let modelIdentifier = DeviceModel.identifier()
            let deviceModel = DeviceModel.displayName(identifier: modelIdentifier, fallback: UIDevice.current.model)
            let deviceName = UIDevice.current.name
            let osVersion = UIDevice.current.systemVersion
            let applicationState: Int = {
                switch facetSceneStateName() {
                case "active": return 0
                case "inactive": return 1
                case "background": return 2
                default: return 2
                }
            }()
            let windowScreenFrame = keyWindowScreenFrame()
            let sceneActivationState = keyWindowSceneActivationState()
            #else
            let screenScale = 1.0
            let screenWidth = 0.0
            let screenHeight = 0.0
            let deviceModel = Host.current().localizedName ?? "iOS Device"
            let deviceName: String? = deviceModel
            let modelIdentifier: String? = nil
            let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            let applicationState: Int = 0
            let windowScreenFrame: RectPayload? = nil
            let sceneActivationState: String? = nil
            #endif

            return GetDeviceInfoResult(
                deviceType: "ios",
                deviceModel: deviceModel,
                deviceName: deviceName,
                modelIdentifier: modelIdentifier,
                osVersion: osVersion,
                appBundleId: bundle.bundleIdentifier ?? "unknown",
                appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                appBuildId: Facet.currentAppBuildId(),
                screenWidth: screenWidth,
                screenHeight: screenHeight,
                screenScale: screenScale,
                windowScreenFrame: windowScreenFrame,
                sdkVersion: sdkVersion,
                applicationDeviceId: applicationDeviceId,
                stableDeviceId: StableDeviceId.get(),
                simulatorUdid: ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
                iosWallTsMs: Date().timeIntervalSince1970 * 1000,
                interfaceOrientation: InterfaceOrientation.currentName(),
                applicationState: applicationState,
                sceneActivationState: sceneActivationState
            )
        }
    }
}
