import Foundation

/// planning/188 §4.2 — 嵌入式 selector 子集（app plane 侧实现）。
///
/// 与 DeviceKit runner 的实现是**同一份语义的两个副本**（分属两个仓，无法共享代码），
/// 一致性由 `@ali/facet-protocol` 的 `fixtures/watcher-selector-cases.json` golden 保证。
/// **改这里必须同步改 fixtures 并让四端都跑过。**
///
/// 本文件刻意不依赖 UIKit：求值只作用于归一化的 `WatcherNode`，UIView 投影在
/// `AppAlertWatcher` 里做。这样求值逻辑可以在 macOS 上用 `swift test` 直接跑 golden。

public enum WatcherSelectorError: Error, Equatable {
    case unsupported(String)
    case invalid(String)

    public var code: String {
        switch self {
        case .unsupported: return "E_SELECTOR_UNSUPPORTED_IN_WATCHER"
        case .invalid: return "E_WATCHER_RULE_INVALID"
        }
    }

    public var message: String {
        switch self {
        case .unsupported(let m), .invalid(let m): return m
        }
    }
}

public enum WatcherTextPattern: Equatable {
    case string(value: String, exact: Bool, ignoreCase: Bool)
    case regex(source: String, flags: String)

    func matches(_ actual: String) -> Bool {
        switch self {
        case .string(let value, let exact, let ignoreCase):
            let a = ignoreCase ? actual.lowercased() : actual
            let b = ignoreCase ? value.lowercased() : value
            return exact ? a == b : a.contains(b)
        case .regex(let source, let flags):
            var options: NSRegularExpression.Options = []
            if flags.contains("i") { options.insert(.caseInsensitive) }
            if flags.contains("m") { options.insert(.anchorsMatchLines) }
            if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
            guard let re = try? NSRegularExpression(pattern: source, options: options) else { return false }
            return re.firstMatch(in: actual, options: [], range: NSRange(actual.startIndex..., in: actual)) != nil
        }
    }

    static func parse(_ raw: Any) throws -> WatcherTextPattern {
        if let s = raw as? String {
            // 裸字符串 = 精确匹配（与 TS 参考实现的 `typeof pattern === 'string'` 分支一致）
            return .string(value: s, exact: true, ignoreCase: false)
        }
        guard let dict = raw as? [String: Any], let kind = dict["kind"] as? String else {
            throw WatcherSelectorError.invalid("match.value must be a string or TextPattern")
        }
        switch kind {
        case "string":
            guard let value = dict["value"] as? String else {
                throw WatcherSelectorError.invalid("TextPattern.string requires value")
            }
            return .string(
                value: value,
                exact: (dict["exact"] as? Bool) ?? false,
                ignoreCase: (dict["ignoreCase"] as? Bool) ?? false
            )
        case "regex":
            guard let source = dict["source"] as? String, !source.isEmpty else {
                throw WatcherSelectorError.invalid("TextPattern.regex requires a non-empty source")
            }
            return .regex(source: source, flags: (dict["flags"] as? String) ?? "")
        default:
            throw WatcherSelectorError.invalid("unknown TextPattern kind: \(kind)")
        }
    }
}

/// 四端归一化后的最小投影。字段为 nil = 该维度不可用，**一律不参与匹配**
/// （否则 `value: ""` 会命中所有没有该属性的节点）。
public struct WatcherNode: Equatable {
    public let id: String
    public let type: String?
    public let testId: String?
    public let a11yName: String?
    public let label: String?
    public let text: String?
    public let children: [WatcherNode]

    public init(
        id: String,
        type: String? = nil,
        testId: String? = nil,
        a11yName: String? = nil,
        label: String? = nil,
        text: String? = nil,
        children: [WatcherNode] = []
    ) {
        self.id = id
        self.type = type
        self.testId = testId
        self.a11yName = a11yName
        self.label = label
        self.text = text
        self.children = children
    }

    func attribute(_ by: String) -> String? {
        switch by {
        case "testId": return testId
        case "accessibilityName": return a11yName
        case "label": return label
        case "text": return text
        case "type": return type
        default: return nil
        }
    }

    /// 语义树前序。四端必须一致，否则 index / or 的结果会不同。
    public func preorder() -> [WatcherNode] {
        var out: [WatcherNode] = [self]
        for child in children { out.append(contentsOf: child.preorder()) }
        return out
    }
}

public enum WatcherSelector {
    public static let supportedOps: Set<String> = ["match", "and", "or", "descendant", "index"]
    public static let supportedMatchBy: Set<String> = ["testId", "accessibilityName", "label", "text", "type"]

    /// 在 `scope` 子树内求值。不支持的 op / by 抛错，绝不静默返回空集——
    /// 静默会让规则看起来生效而实际没有，是最难排查的失败模式。
    public static func evaluate(_ expr: [String: Any], in scope: WatcherNode) throws -> [WatcherNode] {
        guard let op = expr["op"] as? String else {
            throw WatcherSelectorError.unsupported("selector node has no op")
        }
        guard supportedOps.contains(op) else {
            throw WatcherSelectorError.unsupported("selector op \"\(op)\" is not supported in watcher rules")
        }

        switch op {
        case "match":
            guard let by = expr["by"] as? String else {
                throw WatcherSelectorError.invalid("match requires by")
            }
            guard supportedMatchBy.contains(by) else {
                throw WatcherSelectorError.unsupported("match.by \"\(by)\" is not supported in watcher rules")
            }
            guard let rawValue = expr["value"] else {
                throw WatcherSelectorError.invalid("match requires value")
            }
            let pattern = try WatcherTextPattern.parse(rawValue)
            return scope.preorder().filter { node in
                guard let actual = node.attribute(by) else { return false }
                return pattern.matches(actual)
            }

        case "and":
            guard let items = expr["items"] as? [[String: Any]], !items.isEmpty else {
                throw WatcherSelectorError.invalid("and.items must be a non-empty array")
            }
            var acc: [WatcherNode]?
            for item in items {
                let hit = try evaluate(item, in: scope)
                if acc == nil {
                    acc = hit
                } else {
                    let ids = Set(hit.map(\.id))
                    acc = acc?.filter { ids.contains($0.id) }
                }
                if acc?.isEmpty == true { break }
            }
            return acc ?? []

        case "or":
            guard let items = expr["items"] as? [[String: Any]], !items.isEmpty else {
                throw WatcherSelectorError.invalid("or.items must be a non-empty array")
            }
            var seen = Set<String>()
            var hits: [WatcherNode] = []
            for item in items {
                for node in try evaluate(item, in: scope) where !seen.contains(node.id) {
                    seen.insert(node.id)
                    hits.append(node)
                }
            }
            // 按前序重排，保证与 items 书写顺序无关（四端一致的前提）
            let order = Dictionary(
                uniqueKeysWithValues: scope.preorder().enumerated().map { ($0.element.id, $0.offset) }
            )
            return hits.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }

        case "descendant":
            guard let parent = expr["parent"] as? [String: Any],
                  let child = expr["child"] as? [String: Any] else {
                throw WatcherSelectorError.invalid("descendant requires both parent and child")
            }
            var seen = Set<String>()
            var out: [WatcherNode] = []
            for p in try evaluate(parent, in: scope) {
                for c in try evaluate(child, in: p) where c.id != p.id && !seen.contains(c.id) {
                    seen.insert(c.id)
                    out.append(c)
                }
            }
            return out

        case "index":
            guard let base = expr["base"] as? [String: Any] else {
                throw WatcherSelectorError.invalid("index requires base")
            }
            guard let index = expr["index"] as? Int, index >= 0 else {
                throw WatcherSelectorError.invalid("index must be an integer >= 0")
            }
            let hits = try evaluate(base, in: scope)
            // 越界返回空集，不 clamp——clamp 会静默点错元素
            return index < hits.count ? [hits[index]] : []

        default:
            throw WatcherSelectorError.unsupported("unhandled op \(op)")
        }
    }

    /// 命中时用的维度，供处置记录的 `matchedBy`。a11y 维度优先上报，便于一眼看出规则稳不稳。
    public static func primaryMatchBy(_ expr: [String: Any]) -> String {
        guard let op = expr["op"] as? String else { return "text" }
        switch op {
        case "match":
            return (expr["by"] as? String) ?? "text"
        case "and", "or":
            let items = (expr["items"] as? [[String: Any]]) ?? []
            for preferred in ["testId", "accessibilityName"] {
                for item in items where primaryMatchBy(item) == preferred { return preferred }
            }
            return items.first.map { primaryMatchBy($0) } ?? "text"
        case "descendant":
            return (expr["child"] as? [String: Any]).map { primaryMatchBy($0) } ?? "text"
        case "index":
            return (expr["base"] as? [String: Any]).map { primaryMatchBy($0) } ?? "text"
        default:
            return "text"
        }
    }
}
