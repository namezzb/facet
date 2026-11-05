#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

/// SDK 包版本（MTL 发布版本号）。`sdkVersion` 是线协议版本，不是它。SwiftPM 构建为 nil。
enum SDKPackageVersion {
    static let current: String? = FacetSDKPackageVersion()
}
