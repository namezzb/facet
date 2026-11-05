import XCTest
@testable import FacetSDK
import FacetSDKObjC

final class VirtualViewTreeCollectorTests: XCTestCase {
    func testProjectsVirtualViewNodesWithoutExposingRuntimeFields() {
        let items = VirtualViewNodeProjector.project(
            descriptor: descriptor(),
            nodes: [node(id: "title", className: "Business.Title", text: "业务标题")],
            hostIdentity: 7
        )

        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].cls, "Business.Title")
        XCTAssertEqual(items[0].source, "virtual-view")
        XCTAssertEqual(items[0].virtual, true)
        XCTAssertEqual(items[0].properties?["virtualView.collector.id"], .string("business.demo"))
        XCTAssertEqual(items[0].properties?["businessValue"], .number(42))
    }

    func testProjectsKindStyleImageAndAssociatedData() throws {
        // 采集器直接读元素属性填样式：一张圆角图，一行带软绑定的字；不认识的 kind 不上报
        let image = node(id: "img", className: "Business.Poster")
        image.kind = VirtualViewKindImage
        image.cornerRadius = 4
        image.imageURL = "https://img/x.jpg"
        let text = node(id: "txt", className: "Business.Title", text: "业务标题")
        text.kind = VirtualViewKindText
        text.textColor = .white
        text.textSize = 14
        text.textWeight = 500
        text.associatedData = ["facet.design-tokens": ["textStyle.fontSize": ["token": "posteritem_maintitle", "via": "trace", "soft": true]]]
        let odd = node(id: "odd")
        odd.kind = "sticker"
        odd.textSize = NSNumber(value: Double.nan)

        let items = VirtualViewNodeProjector.project(descriptor: descriptor(), nodes: [image, text, odd], hostIdentity: 7)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].kind, "image")
        XCTAssertEqual(items[0].imgUrl, "https://img/x.jpg")
        XCTAssertEqual(items[0].cornerRadius, 4)
        XCTAssertEqual(items[1].kind, "text")
        XCTAssertEqual(items[1].textColor, "#FFFFFFFF")
        XCTAssertEqual(items[1].textSize, 14)
        XCTAssertEqual(items[1].textWeight, 500)
        XCTAssertEqual(items[1].associatedData?.first?.name, "facet.design-tokens")
        XCTAssertNil(items[2].kind)
        XCTAssertNil(items[2].textSize)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(items[0])) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "image")
        XCTAssertEqual(json["imgUrl"] as? String, "https://img/x.jpg")
    }

    func testDuplicateNodeIdsFailClosed() {
        let items = VirtualViewNodeProjector.project(
            descriptor: descriptor(),
            nodes: [node(id: "same"), node(id: "same")],
            hostIdentity: 7
        )

        XCTAssertTrue(items.isEmpty)
    }

    func testInvalidFrameFailsClosed() {
        let items = VirtualViewNodeProjector.project(
            descriptor: descriptor(),
            nodes: [node(id: "bad", frame: CGRect(x: CGFloat.nan, y: 0, width: -1, height: 10))],
            hostIdentity: 7
        )

        XCTAssertTrue(items.isEmpty)
    }

    private func descriptor() -> VirtualViewCollectorDescriptor {
        VirtualViewCollectorDescriptor(
            identifier: "business.demo",
            displayName: "Demo Business",
            priority: 0
        )
    }

    private func node(
        id: String,
        className: String = "Business.Node",
        frame: CGRect = CGRect(x: 0, y: 0, width: 10, height: 10),
        text: String? = nil
    ) -> VirtualViewNode {
        VirtualViewNode(
            identifier: id,
            className: className,
            frame: frame,
            children: [],
            text: text,
            accessibilityLabel: nil,
            clickable: false,
            longClickable: false,
            enabled: true,
            selected: false,
            focused: false,
            scrollable: false,
            properties: ["businessValue": 42]
        )
    }
}
