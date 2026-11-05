import Foundation

public enum FacetPorts {
    public static var defaultRange: ClosedRange<UInt16> {
        47300...47309
    }
}

public struct FacetConfiguration: Sendable {
    public var portRange: ClosedRange<UInt16>
    public var sdkVersion: Int
    public var builtInPlugins: Set<FacetBuiltinPlugin>
    /// Business-side device identifier supplied by the integrating App, for example UTDID.
    /// Facet never generates this value.
    public var applicationDeviceId: String?

    public init(
        portRange: ClosedRange<UInt16> = FacetPorts.defaultRange,
        sdkVersion: Int = 1,
        applicationDeviceId: String? = nil,
        builtInPlugins: Set<FacetBuiltinPlugin> = Set(FacetBuiltinPlugin.allCases)
    ) {
        self.portRange = portRange
        self.sdkVersion = sdkVersion
        self.builtInPlugins = builtInPlugins.union([.identity])
        self.applicationDeviceId = applicationDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
