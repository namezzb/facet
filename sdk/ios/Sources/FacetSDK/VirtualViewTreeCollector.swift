import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

#if canImport(UIKit)
final class VirtualViewTreeCollector: ViewTreeCollector {
    let businessCollector: VirtualViewCollector
    let collectorID: String
    let priority: Int
    let source = "virtual-view"
    private let descriptor: VirtualViewCollectorDescriptor

    init(_ businessCollector: VirtualViewCollector) {
        self.businessCollector = businessCollector
        descriptor = businessCollector.descriptor
        collectorID = descriptor.identifier
        priority = descriptor.priority
    }

    func canCollect(view: UIView) -> Bool {
        FacetVirtualViewCollectorCanCollect(businessCollector, view)
    }

    func prefetch(completion: @escaping () -> Void) { completion() }

    func collectSubtree(container: UIView) -> [DisplayItem] {
        guard let nodes = FacetVirtualViewCollectorCollect(businessCollector, container) else { return [] }
        return VirtualViewNodeProjector.project(
            descriptor: descriptor,
            nodes: nodes,
            hostIdentity: ObjectIdentifier(container).hashValue
        )
    }

    func markTimedOut() {}
}

enum VirtualViewNodeProjector {
    private static let oidBase = 0x6800_0000
    private static let oidSpan = 0x00FF_FFFF
    private static let maxDepth = 48
    private static let maxNodes = 4_000

    static func project(
        descriptor: VirtualViewCollectorDescriptor,
        nodes: [VirtualViewNode],
        hostIdentity: Int
    ) -> [DisplayItem] {
        let collectorID = descriptor.identifier
        let displayName = descriptor.displayName
        guard !collectorID.isEmpty, !displayName.isEmpty else { return [] }
        var seenIDs = Set<String>()
        var seenOIDs = Set<Int>()
        var nodeCount = 0

        func parse(_ node: VirtualViewNode, depth: Int) -> DisplayItem? {
            nodeCount += 1
            let nodeID = node.identifier
            let className = node.className
            let frame = node.frame
            guard depth <= maxDepth, nodeCount <= maxNodes,
                  !nodeID.isEmpty, seenIDs.insert(nodeID).inserted,
                  !className.isEmpty,
                  frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.size.width.isFinite, frame.size.width >= 0,
                  frame.size.height.isFinite, frame.size.height >= 0 else { return nil }
            let oid = oidFor(hostIdentity: hostIdentity, collectorID: collectorID, nodeID: nodeID)
            guard seenOIDs.insert(oid).inserted else { return nil }
            var children: [DisplayItem] = []
            for child in node.children {
                guard let parsed = parse(child, depth: depth + 1) else { return nil }
                children.append(parsed)
            }
            var properties = node.properties.mapValues(JSONValue.init)
            properties["virtualView.collector.id"] = .string(collectorID)
            properties["virtualView.collector.displayName"] = .string(displayName)
            properties["virtualView.node.id"] = .string(nodeID)
            var item = DisplayItem(
                cls: className, oid: oid,
                frame: RectPayload(
                    x: frame.origin.x,
                    y: frame.origin.y,
                    width: frame.size.width,
                    height: frame.size.height
                ),
                bounds: RectPayload(x: 0, y: 0, width: frame.size.width, height: frame.size.height),
                alpha: 1, isHidden: false,
                accessibilityIdentifier: nil,
                accessibilityLabel: node.accessibilityLabel,
                text: node.text,
                representedAsKeyWindow: nil, windowLevel: nil,
                click: node.clickable, longClick: node.longClickable,
                enabled: node.enabled, selected: node.selected,
                focused: node.focused, scrollable: node.scrollable,
                scrollDirection: nil,
                backgroundColor: node.backgroundColor.flatMap(colorToHex),
                cornerRadius: finite(node.cornerRadius, minimum: 0),
                textColor: node.textColor.flatMap(colorToHex),
                textSize: finite(node.textSize, minimum: .leastNonzeroMagnitude),
                textFont: nil,
                textWeight: node.textWeight.map(\.intValue).flatMap { (1...1000).contains($0) ? $0 : nil },
                textMaxLines: nil, textAlignment: nil, lineHeight: nil, lineSpacing: nil,
                lineCount: nil, truncated: nil,
                textInnerBoundsX: nil, textInnerBoundsY: nil, textInnerBoundsW: nil, textInnerBoundsH: nil,
                clipsToBounds: nil, scrollOffsetX: nil, scrollOffsetY: nil,
                contentWidth: nil, contentHeight: nil,
                contentInsetTop: nil, contentInsetLeft: nil, contentInsetBottom: nil, contentInsetRight: nil,
                safeAreaTop: nil, safeAreaLeft: nil, safeAreaBottom: nil, safeAreaRight: nil,
                elevation: nil, rotation: nil, scaleX: nil, scaleY: nil,
                borderWidth: nil, borderColor: nil,
                classChain: nil, memoryAddress: nil, hostViewController: nil,
                source: "virtual-view", virtual: true,
                properties: properties,
                associatedData: associatedData(node.associatedData),
                subitems: children
            )
            item.kind = node.kind.flatMap { kinds.contains($0) ? $0 : nil }
            item.imgUrl = node.imageURL.flatMap { $0.isEmpty ? nil : $0 }
            return item
        }

        var items: [DisplayItem] = []
        for node in nodes {
            guard let parsed = parse(node, depth: 0) else { return [] }
            items.append(parsed)
        }
        return items
    }

    private static let kinds: Set<String> = [
        VirtualViewKindText, VirtualViewKindImage, VirtualViewKindControl, VirtualViewKindInput, VirtualViewKindContainer,
    ]

    private static func finite(_ number: NSNumber?, minimum: Double) -> Double? {
        guard let value = number?.doubleValue, value.isFinite, value >= minimum else { return nil }
        return value
    }

    /// 分类名 → 字段 的字典按名字排好，转成快照的关联数据分类。
    private static func associatedData(_ raw: [String: [String: Any]]?) -> ViewAssociatedData? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.keys.sorted().compactMap { name in
            raw[name].map { AssociatedDataCategory(name: name, fields: $0.mapValues(JSONValue.init)) }
        }
    }

    private static func oidFor(hostIdentity: Int, collectorID: String, nodeID: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in "\(hostIdentity)\0\(collectorID)\0\(nodeID)".utf8 {
            hash ^= UInt32(byte)
            hash &*= 16_777_619
        }
        return oidBase + Int(hash & 0x7fff_ffff) % oidSpan
    }
}
#endif
