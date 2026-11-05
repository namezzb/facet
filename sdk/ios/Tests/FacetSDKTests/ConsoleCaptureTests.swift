import XCTest
@testable import FacetSDK

final class ConsoleCaptureTests: XCTestCase {
    func testIncrementalReadUsesSequenceCursor() {
        let buffer = ConsoleLogBuffer(maxEntries: 10, maxBytes: 1_024)
        buffer.append(stream: "stdout", message: "one", timestampMs: 1)
        let cursor = buffer.cursor
        buffer.append(stream: "stderr", message: "two", timestampMs: 2)

        let result = buffer.read(afterSequence: cursor, limit: 10)

        XCTAssertEqual(result.entries.map(\.message), ["two"])
        XCTAssertEqual(result.cursor, 2)
    }

    func testBoundedRingReportsDroppedCursor() {
        let buffer = ConsoleLogBuffer(maxEntries: 2, maxBytes: 1_024)
        buffer.append(stream: "stdout", message: "one")
        buffer.append(stream: "stdout", message: "two")
        buffer.append(stream: "stdout", message: "three")

        let result = buffer.read(afterSequence: 0, limit: 10)

        XCTAssertEqual(result.entries.map(\.sequence), [2, 3])
        XCTAssertEqual(result.droppedBeforeSequence, 2)
    }

    func testReadKeepsStreamAndCursorForLongPollResponses() {
        let buffer = ConsoleLogBuffer(maxEntries: 10, maxBytes: 1_024)
        buffer.append(stream: "stdout", message: "before")
        let cursor = buffer.cursor
        buffer.append(stream: "stderr", message: "after")

        let result = buffer.read(afterSequence: cursor, limit: 500)

        XCTAssertEqual(result.entries.map(\.message), ["after"])
        XCTAssertEqual(result.entries.map(\.stream), ["stderr"])
        XCTAssertEqual(result.cursor, cursor + 1)
        XCTAssertNil(result.droppedBeforeSequence)
    }

    func testLongPollReturnsImmediatelyWhenCaptureIsDisabled() {
        let completed = expectation(description: "long poll completed")

        ConsoleCapture.shared.read(afterSequence: 0, limit: 10, waitMs: 2_000) { result in
            XCTAssertFalse(result.enabled)
            XCTAssertTrue(result.entries.isEmpty)
            completed.fulfill()
        }

        wait(for: [completed], timeout: 0.5)
    }
}
