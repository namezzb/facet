#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

final class ViewDataProviderTests: XCTestCase {
    func testCaptureKeepsProviderSessionAndScopeForOneSnapshot() {
        let owner = UIView()
        let state = SessionState()
        let provider = TestProvider(owner: owner, state: state)
        ViewDataProviderRegistry.register(provider)

        let context = ViewDataCaptureContext(captureId: "capture-test")
        let capture = ViewDataProviderRegistry.openCapture(context: context)
        let result = capture.query(for: owner)

        XCTAssertEqual(state.openCount, 1)
        XCTAssertEqual(state.queryCount, 1)
        XCTAssertEqual(result?.scope.rawValue, AssociatedDataScope.subtree.rawValue)
        XCTAssertEqual(result?.data.first?.name, "业务数据")
        XCTAssertEqual(result?.data.first?.fields?["item_id"], .string("item-1"))

        capture.close()
        capture.close()
        XCTAssertEqual(state.closeCount, 1)
    }

    func testCaptureMergesEveryProviderAndKeepsEachCategoryScope() {
        let cell = UIView()
        let capture = ViewDataRegistryCapture(sessions: [
            FixedSession(categories: [["name": "业务数据", "fields": ["item_id": "item-1"]]], scope: .subtree),
            FixedSession(categories: [
                ["name": "facet.design-tokens", "fields": ["style.backgroundColor": ["token": "ykn_primaryBackground"]]],
                ["name": "业务数据", "fields": ["item_id": "shadowed"]],
            ], scope: .selfOnly),
            FixedSession(categories: [], scope: .selfOnly),
        ])

        let result = capture.query(for: cell)

        XCTAssertEqual(result?.scope, .subtree)
        XCTAssertEqual(result?.data.map(\.name), ["业务数据", "facet.design-tokens"])
        XCTAssertNil(result?.data[0].scope)
        XCTAssertEqual(result?.data[0].fields?["item_id"], .string("item-1"))
        XCTAssertEqual(result?.data[1].scope, .selfOnly)
        XCTAssertNil(ViewDataRegistryCapture(sessions: [FixedSession(categories: [], scope: .subtree)]).query(for: cell))
    }

    func testSharedDataStoreEvaluatesEachKeyOnceAndIsCaptureLocal() {
        let firstStore = CaptureSharedDataStore()
        var producerCalls = 0

        let first = firstStore.getOrPut(key: "comp:1") {
            producerCalls += 1
            return ["id": .string("first")]
        }
        let second = firstStore.getOrPut(key: "comp:1") {
            producerCalls += 1
            return ["id": .string("second")]
        }

        XCTAssertEqual(producerCalls, 1)
        XCTAssertEqual(first, second)
        XCTAssertEqual(firstStore.snapshot()?["comp:1"]?["id"], .string("first"))

        let secondStore = CaptureSharedDataStore()
        XCTAssertNil(secondStore.snapshot())
    }
}

private final class FixedSession: ViewDataCaptureSession {
    private let categories: NSArray
    private let scope: AssociatedDataScope

    init(categories: [[String: Any]], scope: AssociatedDataScope) {
        self.categories = categories as NSArray
        self.scope = scope
    }

    func associatedData(for view: UIView) -> AssociatedDataContribution? {
        AssociatedDataContribution(categories: categories, scope: scope)
    }
}

private final class SessionState {
    var openCount = 0
    var queryCount = 0
    var closeCount = 0
}

private final class TestProvider: FacetViewDataProvider {
    private weak var owner: UIView?
    private let state: SessionState

    init(owner: UIView, state: SessionState) {
        self.owner = owner
        self.state = state
    }

    func openCapture(context: ViewDataCaptureContext) -> ViewDataCaptureSession {
        state.openCount += 1
        return TestSession(owner: owner, state: state)
    }
}

private final class TestSession: ViewDataCaptureSession {
    private weak var owner: UIView?
    private let state: SessionState

    init(owner: UIView?, state: SessionState) {
        self.owner = owner
        self.state = state
    }

    func associatedData(for view: UIView) -> AssociatedDataContribution? {
        guard view === owner else { return nil }
        state.queryCount += 1
        return AssociatedDataContribution(
            categories: [["name": "业务数据", "fields": ["item_id": "item-1"]]] as NSArray,
            scope: .subtree
        )
    }

    func close() {
        state.closeCount += 1
    }
}
#endif
