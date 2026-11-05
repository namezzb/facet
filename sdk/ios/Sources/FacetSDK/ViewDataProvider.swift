#if canImport(UIKit)
import UIKit
import Foundation
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

// MARK: - Capture-scoped provider API

public struct AssociatedDataContribution {
    public let categories: NSArray
    public let scope: AssociatedDataScope

    public init(categories: NSArray, scope: AssociatedDataScope = .selfOnly) {
        self.categories = categories
        self.scope = scope
    }
}

public final class ViewDataCaptureContext {
    public let captureId: String
    public let sharedData: CaptureSharedDataStore
    /// The caller asked for design-token bindings (`facet.design-tokens`, getHierarchySnapshot param
    /// `designTokens`). Design-token providers report only when this is true; off unless the client asks
    /// (web DESIGN view, `snapshot capture --design-tokens`).
    public let designTokens: Bool

    public init(
        captureId: String = UUID().uuidString.lowercased(),
        sharedData: CaptureSharedDataStore = CaptureSharedDataStore(),
        designTokens: Bool = false
    ) {
        self.captureId = captureId
        self.sharedData = sharedData
        self.designTokens = designTokens
    }
}

public protocol FacetViewDataProvider: AnyObject {
    func openCapture(context: ViewDataCaptureContext) -> ViewDataCaptureSession
}

public protocol ViewDataCaptureSession: AnyObject {
    func associatedData(for view: UIView) -> AssociatedDataContribution?
    func close()
}

public extension ViewDataCaptureSession {
    func close() {}
}

// MARK: - Registry

struct ViewDataCaptureResult {
    let data: ViewAssociatedData
    let scope: AssociatedDataScope
}

final class ViewDataRegistryCapture {
    private let sessions: [ViewDataCaptureSession]
    private let closeLock = NSLock()
    private var closed = false

    init(sessions: [ViewDataCaptureSession]) {
        self.sessions = sessions
    }

    /// Every provider contributes: categories are merged in registration order, and a name already
    /// taken by an earlier provider is skipped. The node scope is the first contribution's; a category
    /// from a contribution with a different scope carries its own, so e.g. a cell keeps its SUBTREE
    /// business data and its SELF design-token bindings side by side.
    func query(for view: UIView) -> ViewDataCaptureResult? {
        var merged: ViewAssociatedData = []
        var names = Set<String>()
        var nodeScope: AssociatedDataScope?
        for session in sessions {
            guard let contribution = session.associatedData(for: view),
                  let data = ViewDataProviderRegistry.convertCategories(contribution.categories), !data.isEmpty else {
                continue
            }
            let scope = nodeScope ?? contribution.scope
            nodeScope = scope
            for var category in data where names.insert(category.name).inserted {
                if contribution.scope != scope { category.scope = contribution.scope }
                merged.append(category)
            }
        }
        guard let nodeScope, !merged.isEmpty else { return nil }
        return ViewDataCaptureResult(data: merged, scope: nodeScope)
    }

    func close() {
        closeLock.lock()
        guard !closed else {
            closeLock.unlock()
            return
        }
        closed = true
        closeLock.unlock()
        sessions.reversed().forEach { $0.close() }
    }
}

public enum ViewDataProviderRegistry {
    private static let lock = NSLock()
    private static var providers: [FacetViewDataProvider] = []

    public static func register(_ provider: FacetViewDataProvider) {
        lock.lock()
        defer { lock.unlock() }
        providers.append(provider)
    }

    static func openCapture(context: ViewDataCaptureContext = ViewDataCaptureContext()) -> ViewDataRegistryCapture {
        lock.lock()
        let snapshot = providers
        lock.unlock()
        return ViewDataRegistryCapture(sessions: snapshot.map { $0.openCapture(context: context) })
    }

    static func query(for view: UIView) -> ViewDataCaptureResult? {
        let capture = openCapture()
        defer { capture.close() }
        return capture.query(for: view)
    }

    fileprivate static func convertCategories(_ raw: NSArray) -> ViewAssociatedData? {
        var result: ViewAssociatedData = []
        for case let catDict as NSDictionary in raw {
            guard let name = catDict["name"] as? String else { continue }

            if let ref = catDict["ref"] as? String {
                result.append(AssociatedDataCategory(name: name, ref: ref))
                continue
            }

            guard let rawFields = catDict["fields"] as? NSDictionary else { continue }
            var fields: [String: JSONValue] = [:]
            for case let (key as NSString, value) in rawFields {
                if let jv = strictJSONValue(value) {
                    fields[key as String] = jv
                }
            }
            if !fields.isEmpty {
                result.append(truncateCategory(AssociatedDataCategory(name: name, fields: fields)))
            }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Strict JSON value conversion

    private static func strictJSONValue(_ value: Any) -> JSONValue? {
        if value is NSNull { return nil }

        if let num = value as? NSNumber {
            // NSNumber(bool) 和 NSNumber(int 0/1) 都可能匹配 CFBoolean。
            // 用 objCType 区分：Bool 是 "c"(char)，Int 是 "i"/"q" 等。
            // 只有 objCType == "c" 且值为 0 或 1 且原始来源是 kCFBooleanTrue/kCFBooleanFalse 才当 bool。
            let objcType = String(cString: num.objCType)
            if objcType == "c" && (num === kCFBooleanTrue || num === kCFBooleanFalse) {
                return .bool(num.boolValue)
            }
            let d = num.doubleValue
            if d.isNaN || d.isInfinite {
                NSLog("[FacetSDK][ViewDataProvider] skipping NaN/Infinity value")
                return nil
            }
            return .number(d)
        }

        if let str = value as? String {
            return .string(str)
        }

        if let dict = value as? NSDictionary {
            var obj: [String: JSONValue] = [:]
            for (k, v) in dict {
                guard let key = k as? NSString else {
                    NSLog("[FacetSDK][ViewDataProvider] skipping non-string dict key: %@", String(describing: type(of: k)))
                    continue
                }
                if let jv = strictJSONValue(v) {
                    obj[key as String] = jv
                }
            }
            return obj.isEmpty ? nil : .object(obj)
        }

        if let arr = value as? NSArray {
            var items: [JSONValue] = []
            for item in arr {
                if let jv = strictJSONValue(item) {
                    items.append(jv)
                }
            }
            return items.isEmpty ? nil : .array(items)
        }

        NSLog("[FacetSDK][ViewDataProvider] skipping unsupported type: %@", String(describing: type(of: value)))
        return nil
    }

    // MARK: - Per-category truncation (256KB limit)

    private static let categoryByteLimit = 256 * 1024

    private static func truncateCategory(_ category: AssociatedDataCategory) -> AssociatedDataCategory {
        guard let fields = category.fields else { return category }
        guard let fullData = try? JSONEncoder().encode(fields) else { return category }
        if fullData.count <= categoryByteLimit { return category }

        var retained: [String: JSONValue] = [:]
        var truncatedKeys: [String] = []
        var currentSize = 2

        for (key, value) in fields {
            if let entryData = try? JSONEncoder().encode([key: value]) {
                if currentSize + entryData.count <= categoryByteLimit {
                    retained[key] = value
                    currentSize += entryData.count
                } else {
                    truncatedKeys.append(key)
                }
            } else {
                truncatedKeys.append(key)
            }
        }

        if truncatedKeys.isEmpty { return AssociatedDataCategory(name: category.name, fields: retained) }

        retained["_truncated"] = .bool(true)
        retained["_bytes"] = .number(Double(fullData.count))
        retained["_truncatedKeys"] = .array(truncatedKeys.map { .string($0) })
        return AssociatedDataCategory(name: category.name, fields: retained)
    }
}

// MARK: - Capture-local shared data

public final class CaptureSharedDataStore {
    private let lock = NSLock()
    private var store: [String: [String: JSONValue]] = [:]

    public init() {}

    public func getOrPut(
        key: String,
        producer: () -> [String: JSONValue]
    ) -> [String: JSONValue] {
        lock.lock()
        defer { lock.unlock() }
        if let existing = store[key] { return existing }
        let value = producer()
        store[key] = value
        return value
    }

    public func snapshot() -> [String: [String: JSONValue]]? {
        lock.lock()
        defer { lock.unlock() }
        return store.isEmpty ? nil : store
    }
}
#endif
