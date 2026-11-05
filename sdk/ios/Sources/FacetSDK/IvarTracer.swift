import Foundation
#if canImport(ObjectiveC)
import ObjectiveC
#endif
#if canImport(UIKit)
import UIKit
#endif

/// 一条「谁持有这个对象」的溯源：`hostClassName.ivarName` 指向被采集的 view / layer。
/// 只进 `DisplayItem.ivarTraces` → Server `ViewNode.debug.ivarTraces`，不参与 identity / selector。
public struct IvarTrace: Codable, Equatable, Sendable {
    public let hostClassName: String
    public let ivarName: String
    /// "superview" | "superlayer" | ""。空串表示只知道持有关系、不知道层级关系（与旧 harness SDK 同义）。
    public let relation: String
    /// 声明属性的类的原始 NSStringFromClass 名称（含 Swift private mangling），不改变展示名。
    public let qualifiedHostClassName: String?

    public init(hostClassName: String, ivarName: String, relation: String, qualifiedHostClassName: String? = nil) {
        self.hostClassName = hostClassName
        self.ivarName = ivarName
        self.relation = relation
        self.qualifiedHostClassName = qualifiedHostClassName
    }
}

/// ivar 溯源的采集范围。**内部类型**：宿主只看得到 `Facet.ivarTraceEnabled` 这个布尔开关，
/// 产品路径永远只在 `.off` 与 `.appClasses` 之间取值（planning/65 §3.3）。
enum IvarTraceScope: String, Sendable {
    case off
    /// 宿主对象的类链进入系统框架（UIKit / QuartzCore / Foundation …）即截止，只扫 App 自己的类。
    case appClasses
    /// 一路扫到 NSObject，含 UIKit 私有 ivar —— 旧 harness SDK 的口径。输出全是框架内部持有，
    /// 只用来量成本上界（65 §4.1），**不对宿主开放**；要再测就改这里的调用方并自己出一版包。
    case allClasses
}

#if canImport(UIKit)
/// 一次 hierarchy capture 内的溯源索引。按对象身份查，capture 结束即丢弃，不往被观察对象上挂关联对象。
struct IvarTraceIndex {
    private(set) var traces: [ObjectIdentifier: [IvarTrace]] = [:]
    /// 被枚举过 ivar 的宿主对象数（view + VC + 纯 layer）。
    private(set) var hostCount = 0
    /// `object_getIvar` / Mirror child 读取次数，衡量的是反射量而不是节点数。
    private(set) var ivarReads = 0
    private(set) var elapsedMs: Double = 0

    func traces(for object: AnyObject) -> [IvarTrace]? {
        traces[ObjectIdentifier(object)]
    }

    fileprivate mutating func append(_ trace: IvarTrace, to target: AnyObject) {
        traces[ObjectIdentifier(target), default: []].append(trace)
    }

    fileprivate mutating func noteHost() { hostCount += 1 }
    fileprivate mutating func noteReads(_ count: Int) { ivarReads += count }
    fileprivate mutating func finish(elapsedMs: Double) { self.elapsedMs = elapsedMs }
}

/// ObjC runtime ivar 枚举 + Swift `Mirror` 的持有者溯源。
///
/// 与旧 harness SDK（YHTraceManager）同源，两处刻意不同：
/// 1. 不用 `objc_setAssociatedObject` 往目标对象上打标，改成 capture 内的身份字典，零副作用；
/// 2. 每个类的候选 ivar（对象类型、非 weak）只枚举一次并缓存 —— `class_copyIvarList` 是每个宿主
///    都要付的固定成本，缓存后每个宿主只剩 `object_getIvar` 读值。
///
/// 只在主线程调用（与 hierarchy 遍历同一段主线程时间）。
enum IvarTracer {
    private struct CandidateIvar {
        let name: String
        let ivar: Ivar
    }

    private static var candidateCache: [ObjectIdentifier: [CandidateIvar]] = [:]
    private static var systemClassCache: [ObjectIdentifier: Bool] = [:]

    static func trace(windows: [UIWindow], scope: IvarTraceScope) -> IvarTraceIndex {
        var index = IvarTraceIndex()
        guard scope != .off else { return index }
        let started = DispatchTime.now()
        for window in windows {
            traceLayerTree(window.layer, depth: 0, scope: scope, into: &index)
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds &- started.uptimeNanoseconds) / 1_000_000
        index.finish(elapsedMs: elapsed)
        return index
    }

    /// 与采集器同一条主干：layer 树，hostView 经 `layer.delegate` 反查。
    private static func traceLayerTree(_ layer: CALayer, depth: Int, scope: IvarTraceScope, into index: inout IvarTraceIndex) {
        if depth > 48 { return }
        let hostView = (layer.delegate as? UIView).flatMap { $0.layer === layer ? $0 : nil }
        if let hostView {
            markIvars(of: hostView, scope: scope, into: &index)
            // VC 本身不在 layer 树里；只在它的根视图这一层扫一次，否则每个子视图都会重复扫同一个 VC。
            if let viewController = hostView.next as? UIViewController, viewController.viewIfLoaded === hostView {
                markIvars(of: viewController, scope: scope, into: &index)
            }
        } else {
            markIvars(of: layer, scope: scope, into: &index)
        }
        for sublayer in layer.sublayers ?? [] {
            traceLayerTree(sublayer, depth: depth + 1, scope: scope, into: &index)
        }
    }

    static func markIvars(of host: AnyObject, scope: IvarTraceScope, into index: inout IvarTraceIndex) {
        index.noteHost()
        var seenNames = Set<String>()
        var cls: AnyClass? = object_getClass(host)
        while let current = cls, current != NSObject.self {
            if scope == .appClasses && isSystemClass(current) { break }
            let className = declaringClassName(current)
            let candidates = candidateIvars(of: current)
            index.noteReads(candidates.count)
            for candidate in candidates {
                guard let value = object_getIvar(host, candidate.ivar) as AnyObject?, value !== host else { continue }
                guard isInteresting(value), !isOwnLayer(host: host, value: value) else { continue }
                seenNames.insert(candidate.name)
                index.append(
                    IvarTrace(hostClassName: className, ivarName: candidate.name, relation: relation(host: host, value: value),
                              qualifiedHostClassName: NSStringFromClass(current)),
                    to: value
                )
            }
            // 非系统类再补一遍 Mirror：纯 Swift 存储属性（Optional / lazy / 非 @objc 类型）在 ObjC runtime
            // 里没有 encoding；ObjC 类的 Mirror 没有 children，白走一趟很便宜。系统类不补，ObjC 已覆盖。
            if !isSystemClass(current) {
                markSwiftStoredProperties(of: host, declaredBy: current, className: className, seenNames: &seenNames, into: &index)
            }
            cls = class_getSuperclass(current)
        }
    }

    /// Swift 类型描述不带模块名、也不会像 NSStringFromClass 那样把 private 类印成 `_TtC…` 混淆名；
    /// 与 `simpleClassName(for:)` 的展示口径一致。
    private static func declaringClassName(_ cls: AnyClass) -> String {
        let full = String(describing: cls)
        if let lastDot = full.lastIndex(of: ".") { return String(full[full.index(after: lastDot)...]) }
        return full
    }

    // MARK: - ObjC runtime

    private static func candidateIvars(of cls: AnyClass) -> [CandidateIvar] {
        let key = ObjectIdentifier(cls)
        if let cached = candidateCache[key] { return cached }
        var count: UInt32 = 0
        var candidates: [CandidateIvar] = []
        if let list = class_copyIvarList(cls, &count) {
            defer { free(list) }
            for i in 0..<Int(count) {
                let ivar = list[i]
                // 只读对象类型的 ivar（encoding 以 '@' 开头）；weak（含 'W'）跳过 —— 反向引用不代表持有，
                // 而且 object_getIvar 读已释放的 weak 槽位可能拿到悬垂指针。
                guard let encoding = ivar_getTypeEncoding(ivar), encoding.pointee == 0x40 else { continue }
                if strchr(encoding, 0x57) != nil { continue }
                guard let rawName = ivar_getName(ivar) else { continue }
                let name = String(cString: rawName)
                if name.isEmpty { continue }
                candidates.append(CandidateIvar(name: name, ivar: ivar))
            }
        }
        candidateCache[key] = candidates
        return candidates
    }

    /// 类所在的镜像是否系统框架：设备上在 /System/Library，模拟器 runtime 根下也含 /System/Library/；
    /// App 包（含内嵌 framework / Pods）与测试 bundle 都不在这两处。
    static func isSystemClass(_ cls: AnyClass) -> Bool {
        let key = ObjectIdentifier(cls)
        if let cached = systemClassCache[key] { return cached }
        var system = false
        if let image = class_getImageName(cls) {
            let path = String(cString: image)
            system = path.contains("/System/Library/") || path.hasPrefix("/usr/lib/")
        }
        systemClassCache[key] = system
        return system
    }

    // MARK: - Swift Mirror

    /// 纯 Swift 存储属性（Optional 包装、lazy var、非 @objc 类型）在 ObjC runtime 里看不到 encoding，
    /// 用 Mirror 补；只走到 `declaredBy` 这一层，超类由 ObjC 循环继续处理。
    private static func markSwiftStoredProperties(
        of host: AnyObject, declaredBy cls: AnyClass, className: String,
        seenNames: inout Set<String>, into index: inout IvarTraceIndex
    ) {
        var mirror: Mirror? = Mirror(reflecting: host)
        while let current = mirror, (current.subjectType as? AnyClass) != cls {
            mirror = current.superclassMirror
        }
        guard let level = mirror else { return }
        index.noteReads(Int(level.children.count))
        for child in level.children {
            guard var name = child.label else { continue }
            if name.hasPrefix("$__lazy_storage_$_") { name.removeFirst("$__lazy_storage_$_".count) }
            if seenNames.contains(name) { continue }
            guard let value = unwrapOptional(child.value) as AnyObject?, value !== host, isInteresting(value) else { continue }
            seenNames.insert(name)
            index.append(
                IvarTrace(hostClassName: className, ivarName: name, relation: relation(host: host, value: value),
                          qualifiedHostClassName: NSStringFromClass(cls)),
                to: value
            )
        }
    }

    private static func unwrapOptional(_ any: Any) -> Any? {
        let mirror = Mirror(reflecting: any)
        guard mirror.displayStyle == .optional else { return any }
        return mirror.children.first?.value
    }

    // MARK: - Shared rules

    /// `UIView._layer` / `_layerRetained` 指向 view 自己的 layer：每个节点都有、不含任何溯源信息，
    /// allClasses 口径下会给全树每个节点各挂两条，直接跳过。
    private static func isOwnLayer(host: AnyObject, value: AnyObject) -> Bool {
        guard let hostView = host as? UIView, let layer = value as? CALayer else { return false }
        return layer === hostView.layer
    }

    private static func isInteresting(_ value: AnyObject) -> Bool {
        value is UIView || value is CALayer || value is UIViewController || value is UIGestureRecognizer
    }

    private static func relation(host: AnyObject, value: AnyObject) -> String {
        if let hostView = host as? UIView {
            if let view = value as? UIView, view.superview === hostView { return "superview" }
            if let layer = value as? CALayer, layer.superlayer === hostView.layer { return "superview" }
        } else if let hostLayer = host as? CALayer, let layer = value as? CALayer, layer.superlayer === hostLayer {
            return "superlayer"
        }
        return ""
    }
}
#endif
