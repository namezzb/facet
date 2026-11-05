import Foundation

/// 关联数据的作用域：只给自己，还是连同子树。不依赖 UIKit（macOS 的 `swift build` 也要编得过）。
public enum AssociatedDataScope: String, Encodable {
    case selfOnly = "self"
    case subtree = "subtree"
}

/// 业务自定义组件数据，有序数组保证 category 显示顺序。
/// fields 和 ref 互斥——有 ref 时 fields 省略，面板从 sharedAssociatedData 解引用。
public struct AssociatedDataCategory: Encodable, Equatable {
    public var name: String
    public var fields: [String: JSONValue]?
    public var ref: String?
    /// Set only when it differs from the node's `associatedDataScope` (several providers on one view).
    public var scope: AssociatedDataScope?

    public init(name: String, fields: [String: JSONValue]) {
        self.name = name
        self.fields = fields
    }

    public init(name: String, ref: String) {
        self.name = name
        self.ref = ref
    }
}

public typealias ViewAssociatedData = [AssociatedDataCategory]
