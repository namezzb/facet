import XCTest
@testable import FacetSDK

final class CollectorRegistryTests: XCTestCase {
    func testSameSourceEnginesRequireAnUnambiguousNodeOwner() throws {
        let registry = CollectorRegistry()
        let first = FakeCollector(id: "engine-one", source: "flutter", nodeId: 10)
        let second = FakeCollector(id: "engine-two", source: "flutter", nodeId: 20)
        try registry.registerAll([first, second])
        XCTAssertNil(registry.collector(forSource: "flutter"))
        XCTAssertTrue(registry.collector(forSource: "flutter", oid: 10) === first)
        XCTAssertTrue(registry.collector(forSource: "flutter", oid: 20) === second)
        XCTAssertNil(registry.collector(forSource: "flutter", oid: 99))
    }
    func testHighestPriorityCollectorWinsAcrossUnifiedRegistry() throws {
        let registry = CollectorRegistry()
        let low = FakeCollector(id: "low", priority: 1)
        let high = FakeCollector(id: "high", priority: 10)
        try registry.registerAll([low, high])

        XCTAssertTrue(registry.collector(for: UIView()) === high)
    }

    func testEqualPriorityMatchFailsClosed() throws {
        let registry = CollectorRegistry()
        try registry.registerAll([
            FakeCollector(id: "one", priority: 3),
            FakeCollector(id: "two", priority: 3),
        ])

        XCTAssertNil(registry.collector(for: UIView()))
    }

    func testDuplicateIDsRejectTheWholeBatch() {
        let registry = CollectorRegistry()
        XCTAssertThrowsError(try registry.registerAll([
            FakeCollector(id: "same"),
            FakeCollector(id: "same"),
        ]))
        XCTAssertNil(registry.collector(for: UIView()))
    }
}

private final class FakeCollector: ViewTreeCollector {
    let collectorID: String
    let priority: Int
    let source: String
    let nodeId: Int?

    init(id: String, priority: Int = 0, source: String? = nil, nodeId: Int? = nil) {
        collectorID = id
        self.priority = priority
        self.source = source ?? id
        self.nodeId = nodeId
    }

    func canCollect(view: UIView) -> Bool { true }
    func ownsNode(oid: Int) -> Bool { oid == nodeId }
    func prefetch(completion: @escaping () -> Void) { completion() }
    func collectSubtree(container: UIView) -> [DisplayItem] { [] }
    func markTimedOut() {}
}
