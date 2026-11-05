import XCTest
@testable import FacetSDK

final class CollectorNodeIdsTests: XCTestCase {
    func testSameLocalIdsInDifferentEnginesStayDistinct() {
        let first = CollectorNodeIds(), second = CollectorNodeIds()
        first.beginEpoch("a"); second.beginEpoch("a")
        let id = first.global(17)!
        XCTAssertNotEqual(id, second.global(17))
        XCTAssertEqual(id, first.global(17))
        XCTAssertEqual(first.local(id), 17)
        XCTAssertNil(second.local(id))
    }
    func testEpochAndPruningInvalidateOldReferences() {
        let ids = CollectorNodeIds()
        XCTAssertNil(ids.global(17))
        ids.beginEpoch("one"); let old = ids.global(17)!
        ids.beginEpoch("two"); XCTAssertNil(ids.local(old))
        let current = ids.global(17)!
        XCTAssertNotEqual(old, current)
        ids.retain([]); XCTAssertNil(ids.local(current))
        XCTAssertNotEqual(current, ids.global(17))
        ids.clear(); XCTAssertNil(ids.global(17))
    }
    func testDelayedReplyCannotAllocateIdsInANewEngineEpoch() {
        let ids = CollectorNodeIds()
        ids.beginEpoch("before")
        let old = ids.global(7, expectedEpoch: "before")!
        let request = ids.resolve(old)!
        XCTAssertEqual(request.local, 7)
        XCTAssertEqual(request.epoch, "before")
        ids.beginEpoch("after")
        XCTAssertNil(ids.resolve(old))
        XCTAssertNil(ids.global(request.local, expectedEpoch: request.epoch))
        let current = ids.global(7, expectedEpoch: "after")!
        XCTAssertEqual(ids.resolve(current)?.epoch, "after")
        XCTAssertNotEqual(old, current)
    }
}
