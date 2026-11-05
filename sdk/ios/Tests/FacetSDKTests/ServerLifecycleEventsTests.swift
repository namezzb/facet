@testable import FacetSDK
import XCTest

final class ServerLifecycleEventsTests: XCTestCase {
    /// EventStore 是进程级单例：只看这次调用之后新记的那几条。
    private func recorded(_ action: () -> Void) -> [SDKEvent] {
        let before = EventStore.shared.list(sinceEventId: nil).last?.id
        action()
        return EventStore.shared.list(sinceEventId: before ?? "0")
    }

    func testResumeWaitingForCancelRecordsThePendingPort() {
        let events = recorded { ServerLifecycleEvents.recordResume(starting: false, pendingPort: 47300) }
        XCTAssertEqual(events.map(\.tag), [ServerLifecycleEvents.resume])
        XCTAssertEqual(events[0].params["action"], .string("waitingForCancel"))
        XCTAssertEqual(events[0].params["port"], .number(47300))
    }

    func testResumeStartingHasNoPort() {
        let event = recorded { ServerLifecycleEvents.recordResume(starting: true, pendingPort: nil) }.first
        XCTAssertEqual(event?.params["action"], .string("starting"))
        XCTAssertNil(event?.params["port"])
    }

    func testSuspendedRecordsWhetherThereWasAListener() {
        let events = recorded {
            ServerLifecycleEvents.recordSuspended(port: 47300)
            ServerLifecycleEvents.recordSuspended(port: nil)
        }
        XCTAssertEqual(events.map(\.tag), [ServerLifecycleEvents.suspended, ServerLifecycleEvents.suspended])
        XCTAssertEqual(events[0].params["hadSocket"], .bool(true))
        XCTAssertEqual(events[0].params["port"], .number(47300))
        XCTAssertEqual(events[1].params["hadSocket"], .bool(false))
        XCTAssertNil(events[1].params["port"])
    }

    private struct PortBusy: Error, CustomStringConvertible { var description: String { "Address already in use" } }

    func testBindFailedRecordsEachPortAndWhereItFallsBackTo() {
        let events = recorded {
            ServerLifecycleEvents.recordBindFailed(port: 47300, nextPort: 47301, error: PortBusy())
            ServerLifecycleEvents.recordBindFailed(port: 47309, nextPort: nil, error: PortBusy())
        }
        XCTAssertEqual(events.map(\.tag), [ServerLifecycleEvents.bindFailed, ServerLifecycleEvents.bindFailed])
        XCTAssertEqual(events[0].params["portStart"], .number(47300))
        XCTAssertEqual(events[0].params["portEnd"], .number(47300))
        XCTAssertEqual(events[0].params["nextPort"], .number(47301))
        XCTAssertEqual(events[0].params["error"], .string("Address already in use"))
        XCTAssertNil(events[1].params["nextPort"])
    }

    func testListenerFailingAfterReadyRecordsTheError() {
        let event = recorded {
            ServerLifecycleEvents.recordAcceptLoopExited(
                port: 47309, stopped: false, backgrounded: false, restarting: false, error: PortBusy()
            )
        }.first
        XCTAssertEqual(event?.tag, ServerLifecycleEvents.acceptLoopExited)
        XCTAssertEqual(event?.params["error"], .string("Address already in use"))
    }

    func testListenerCancelledRecordsWhetherItRestarts() {
        let event = recorded {
            ServerLifecycleEvents.recordAcceptLoopExited(port: 47300, stopped: false, backgrounded: true, restarting: false)
        }.first
        XCTAssertEqual(event?.tag, ServerLifecycleEvents.acceptLoopExited)
        XCTAssertEqual(event?.params["port"], .number(47300))
        XCTAssertEqual(event?.params["stopped"], .bool(false))
        XCTAssertEqual(event?.params["backgrounded"], .bool(true))
        XCTAssertEqual(event?.params["restarting"], .bool(false))
        XCTAssertNil(event?.params["error"])
    }

    func testListeningAndStartSkipped() {
        let events = recorded {
            ServerLifecycleEvents.recordListening(port: 47301)
            ServerLifecycleEvents.recordStartSkipped(reason: "stopped")
        }
        XCTAssertEqual(events.map(\.tag), [ServerLifecycleEvents.listening, ServerLifecycleEvents.startSkipped])
        XCTAssertEqual(events[0].params["port"], .number(47301))
        XCTAssertEqual(events[1].params["reason"], .string("stopped"))
    }

    /// 与 Android SDK 同名：工具按一套事件名查两端。
    func testEventNamesMatchAndroid() {
        XCTAssertEqual(
            [ServerLifecycleEvents.listening, ServerLifecycleEvents.bindFailed, ServerLifecycleEvents.acceptLoopExited,
             ServerLifecycleEvents.suspended, ServerLifecycleEvents.resume, ServerLifecycleEvents.startSkipped],
            ["facet.server.listening", "facet.server.bindFailed", "facet.server.acceptLoopExited",
             "facet.server.suspended", "facet.server.resume", "facet.server.startSkipped"]
        )
    }
}
