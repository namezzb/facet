import Foundation
import CoreFoundation

public enum JSONValue: Encodable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(_ value: Any?) {
        switch value {
        case let value as String:
            self = .string(value)
        case let value as NSNumber:
            // Foundation bridges numeric 0/1 to Bool via `as? Bool`. Only actual
            // CFBooleans are booleans; Flutter matrices/IDs must remain numbers.
            self = CFGetTypeID(value) == CFBooleanGetTypeID() ? .bool(value.boolValue) : .number(value.doubleValue)
        case let value as [String: Any]:
            self = .object(value.mapValues { JSONValue($0) })
        case let value as [Any]:
            self = .array(value.map { JSONValue($0) })
        case nil:
            self = .null
        case is NSNull:
            self = .null
        default:
            self = .string(String(describing: value!))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

public struct SDKEvent: Encodable, Equatable {
    public let id: String
    public let tag: String
    public let timestamp: String
    public let params: [String: JSONValue]
}

final class EventStore {
    static let shared = EventStore()

    private let lock = NSLock()
    private var nextId: UInt64 = 1
    private var events: [SDKEvent] = []
    private let maxEvents = 5000
    private let formatter = ISO8601DateFormatter()

    func record(_ tag: String, params: [String: Any] = [:]) {
        lock.lock()
        defer { lock.unlock() }

        let event = SDKEvent(
            id: String(nextId),
            tag: tag,
            timestamp: formatter.string(from: Date()),
            params: params.mapValues { JSONValue($0) }
        )
        nextId += 1
        events.append(event)
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
    }

    func list(sinceEventId: String?) -> [SDKEvent] {
        lock.lock()
        defer { lock.unlock() }

        guard
            let sinceEventId,
            let since = UInt64(sinceEventId)
        else {
            return events
        }
        return events.filter { (UInt64($0.id) ?? 0) > since }
    }
}
