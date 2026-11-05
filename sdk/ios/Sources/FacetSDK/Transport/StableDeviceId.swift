import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 生成并持久化稳定的设备标识符。
/// 同一台物理设备在本地模式和远程模式下返回相同的 ID。
enum StableDeviceId {
    private static let key = "facet.stableDeviceId"

    static func get() -> String {
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }

        let newId = generateStableId()
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }

    private static func generateStableId() -> String {
        #if canImport(UIKit)
        if let vendorId = UIDevice.current.identifierForVendor?.uuidString {
            return "facet-\(vendorId)"
        }
        #endif
        return "facet-\(UUID().uuidString)"
    }
}
