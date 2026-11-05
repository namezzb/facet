import XCTest
@testable import FacetSDK

/// planning/188 §7.1 — 跨端一致性 golden。
///
/// 消费的是 `sdk/fixtures/watcher-selector-cases.json`，与 server TS 参考实现、
/// DeviceKit runner 用**同一份**用例。任一端跑不过，就是那端的实现漂了。
final class WatcherSelectorConformanceTests: XCTestCase {

    private struct Fixtures {
        let trees: [String: Any]
        let cases: [[String: Any]]
        let orderCases: [[String: Any]]
        let ruleCases: [[String: Any]]
    }

    private func loadFixtures() throws -> Fixtures {
        // 从 SDK 包位置回溯到仓库根，再取 protocol 的 fixtures。
        // 找不到就 skip 而不是假通过——静默跳过等于没有这道门禁。
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 {
            dir = dir.deletingLastPathComponent()
            let candidate = dir
                .appendingPathComponent("sdk/fixtures/watcher-selector-cases.json")
            if FileManager.default.fileExists(atPath: candidate.path) {
                let data = try Data(contentsOf: candidate)
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                return Fixtures(
                    trees: json["trees"] as? [String: Any] ?? [:],
                    cases: json["cases"] as? [[String: Any]] ?? [],
                    orderCases: json["orderCases"] as? [[String: Any]] ?? [],
                    ruleCases: json["ruleCases"] as? [[String: Any]] ?? []
                )
            }
        }
        throw XCTSkip("golden fixtures not found; run from within the facet2 repo")
    }

    private func node(from raw: [String: Any]) -> WatcherNode {
        WatcherNode(
            id: raw["id"] as? String ?? "",
            type: raw["type"] as? String,
            testId: raw["testId"] as? String,
            a11yName: raw["a11yName"] as? String,
            label: raw["label"] as? String,
            text: raw["text"] as? String,
            children: (raw["children"] as? [[String: Any]] ?? []).map { node(from: $0) }
        )
    }

    func testSelectorCasesMatchTheSharedGolden() throws {
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.cases.count, 10, "fixtures look truncated")

        for testCase in fixtures.cases {
            let name = testCase["name"] as? String ?? "<unnamed>"
            guard let treeName = testCase["tree"] as? String,
                  let rawTree = fixtures.trees[treeName] as? [String: Any],
                  let selector = testCase["selector"] as? [String: Any],
                  let expected = testCase["expect"] as? [String: Any] else {
                XCTFail("malformed case: \(name)")
                continue
            }
            let scope = node(from: rawTree)

            if let expectedError = expected["error"] as? String {
                do {
                    _ = try WatcherSelector.evaluate(selector, in: scope)
                    XCTFail("\(name): expected the evaluator to reject this selector")
                } catch let error as WatcherSelectorError {
                    XCTAssertEqual(error.code, expectedError, name)
                } catch {
                    XCTFail("\(name): unexpected error type \(error)")
                }
                continue
            }

            let expectedIds = expected["matched"] as? [String] ?? []
            do {
                let hits = try WatcherSelector.evaluate(selector, in: scope)
                XCTAssertEqual(hits.map(\.id), expectedIds, name)
            } catch {
                XCTFail("\(name): unexpected throw \(error)")
            }
        }
    }

    func testEvaluationOrderMatchesTheSharedGolden() throws {
        let fixtures = try loadFixtures()
        for orderCase in fixtures.orderCases {
            let name = orderCase["name"] as? String ?? "<unnamed>"
            guard let rules = orderCase["rules"] as? [[String: Any]],
                  let expected = (orderCase["expect"] as? [String: Any])?["order"] as? [String] else {
                XCTFail("malformed order case: \(name)")
                continue
            }
            let parsed = rules.map { raw in
                AppAlertRule(
                    name: raw["name"] as? String ?? "",
                    priority: raw["priority"] as? Int ?? 0,
                    enabled: raw["enabled"] as? Bool ?? true,
                    watch: ["op": "match", "by": "testId", "value": "x"],
                    tap: ["op": "match", "by": "testId", "value": "y"],
                    allowTextOnlyMatch: false
                )
            }
            let config = AppAlertWatcherConfig(
                enabled: true, rules: parsed, gateOnCommand: true, raw: [:]
            )
            XCTAssertEqual(config.evaluationOrder.map(\.name), expected, name)
        }
    }

    /// a11y 优先：纯文案规则必须被拒，除非显式承认脆弱性。
    func testTextOnlyRulesRequireExplicitOptIn() throws {
        let textOnly: [String: Any] = [
            "name": "text-only",
            "watch": ["op": "match", "by": "text", "value": "确认"],
            "action": ["tap": ["op": "match", "by": "label", "value": "取消"]],
        ]
        XCTAssertThrowsError(try AppAlertRule.parse(textOnly))

        var allowed = textOnly
        allowed["allowTextOnlyMatch"] = true
        XCTAssertNoThrow(try AppAlertRule.parse(allowed))
    }

    func testUnsupportedOpIsRejectedAtParseTime() throws {
        let rule: [String: Any] = [
            "name": "bad",
            "watch": ["op": "pick", "base": ["op": "match", "by": "type", "value": "button"], "strategy": "first"],
            "action": ["tap": ["op": "match", "by": "testId", "value": "x"]],
        ]
        // parse 只做 text-only 判定；不支持的 op 在求值时报出来。
        let parsed = try AppAlertRule.parse(rule)
        XCTAssertThrowsError(try WatcherSelector.evaluate(parsed.watch, in: WatcherNode(id: "r"))) { error in
            XCTAssertEqual((error as? WatcherSelectorError)?.code, "E_SELECTOR_UNSUPPORTED_IN_WATCHER")
        }
    }
}

extension WatcherSelectorConformanceTests {

    /**
     * CR 28889494 #5 —— 规则校验也要跑 golden，兑现 fixtures 头部「四端各跑一遍」。
     *
     * 此前 iOS/Android 只消费 `cases` 与 `orderCases`，`ruleCases` 用手写用例替代——
     * 于是 fixtures 里加一条新的规则校验场景，移动端**不会自动跟进**，四端一致性
     * 只在 selector 求值那半成立。手写用例保留（它们钉的是 parse 的报错形状），
     * 这里补的是与其余三端共用同一份输入。
     */
    func testRuleValidationMatchesGoldenFixtures() throws {
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.ruleCases.count, 5, "ruleCases look truncated")

        for ruleCase in fixtures.ruleCases {
            let name = ruleCase["name"] as? String ?? "<unnamed>"
            guard let raw = ruleCase["rule"] as? [String: Any],
                  let expect = ruleCase["expect"] as? [String: Any],
                  let shouldBeValid = expect["valid"] as? Bool else {
                XCTFail("malformed ruleCase: \(name)")
                continue
            }

            if shouldBeValid {
                XCTAssertNoThrow(try AppAlertRule.parse(raw), "should accept: \(name)")
            } else {
                // 只断言「被拒」，不断言错误码字符串——Swift 侧的错误类型与 TS 的 code
                // 不是同一套表示，强行对齐会把测试变成对实现细节的复写。
                XCTAssertThrowsError(try AppAlertRule.parse(raw), "should reject: \(name)")
            }
        }
    }
}
