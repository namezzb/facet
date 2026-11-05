import Foundation

// MARK: - Cancellation Token

public final class CancellationToken {
    private let lock = NSLock()
    private var _isCancelled = false
    private var handlers: [() -> Void] = []

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    public func cancel() {
        lock.lock()
        guard !_isCancelled else { lock.unlock(); return }
        _isCancelled = true
        let toCall = handlers
        handlers.removeAll()
        lock.unlock()
        toCall.forEach { $0() }
    }

    public func onCancel(_ handler: @escaping () -> Void) {
        lock.lock()
        if _isCancelled { lock.unlock(); handler(); return }
        handlers.append(handler)
        lock.unlock()
    }
}

// MARK: - Capability Protocol

public protocol DevicePluginCapability: AnyObject {
    var capabilityId: String { get }
    var capabilityVersion: String { get }
    var pluginId: String { get }
    var pluginVersion: String { get }
    var methods: [String] { get }
    var events: [String] { get }
    var state: String { get }

    func invoke(method: String, payload: [String: Any]) throws -> [String: Any]
    func invoke(method: String, payload: [String: Any], cancellation: CancellationToken) throws -> [String: Any]
}

public extension DevicePluginCapability {
    var events: [String] { [] }
    var state: String { "ready" }

    func invoke(method: String, payload: [String: Any], cancellation: CancellationToken) throws -> [String: Any] {
        try invoke(method: method, payload: payload)
    }
}

// MARK: - Errors

public enum DevicePluginError: LocalizedError {
    case capabilityNotFound(String)
    case unknownMethod(String)
    case invalidParams(String)
    case timeout(String)
    case cancelled(String)

    public var errorDescription: String? {
        switch self {
        case .capabilityNotFound(let id): return "Capability not found: \(id)"
        case .unknownMethod(let m): return "Unknown method: \(m)"
        case .invalidParams(let msg): return msg
        case .timeout(let id): return "Invocation timed out: \(id)"
        case .cancelled(let id): return "Invocation cancelled: \(id)"
        }
    }

    var code: String {
        switch self {
        case .capabilityNotFound: return "E_CAPABILITY_NOT_FOUND"
        case .unknownMethod: return "E_UNKNOWN_METHOD"
        case .invalidParams: return "E_INVALID_PARAMS"
        case .timeout: return "E_TIMEOUT"
        case .cancelled: return "E_CANCELLED"
        }
    }
}

// MARK: - Factory

public protocol DevicePluginFactory {
    var pluginId: String { get }
    var pluginVersion: String { get }
    var minimumRuntimeVersion: String { get }
    func create(context: DevicePluginContext) -> [DevicePluginCapability]
}

// MARK: - Runtime

public final class DevicePluginRuntime {
    public static let shared = DevicePluginRuntime()

    public static let runtimeVersion = "1.0.0"

    private var capabilities: [String: DevicePluginCapability] = [:]
    private var activeInvocations: [String: CancellationToken] = [:]
    private var subscriptions: [String: EventSubscription] = [:]
    private var registeredPlugins = Set<String>()
    private(set) var diagnostics: [String: (code: String, message: String)] = [:]
    private var eventSequence: UInt64 = 0
    private let lock = NSLock()

    /// 推送出口：WebSocketServer / WebSocketClient 各自注册（见 `EventSenderRegistry`）。
    let senders = EventSenderRegistry()

    private struct EventSubscription {
        let subscriptionId: String
        let capabilityId: String
        let events: [String]
    }

    private init() {}

    // MARK: Registration

    public func register(_ capability: DevicePluginCapability) {
        lock.lock()
        capabilities[capability.capabilityId] = capability
        lock.unlock()
    }

    public func unregister(capabilityId: String) {
        lock.lock()
        capabilities.removeValue(forKey: capabilityId)
        subscriptions = subscriptions.filter { $0.value.capabilityId != capabilityId }
        lock.unlock()
    }

    public func registerFactory(_ factory: DevicePluginFactory) {
        lock.lock()
        if registeredPlugins.contains(factory.pluginId) {
            let msg = "Duplicate plugin: \(factory.pluginId)"
            diagnostics[factory.pluginId] = (code: "E_DUPLICATE_PLUGIN", message: msg)
            lock.unlock()
            NSLog("[DevicePluginRuntime] %@", msg)
            return
        }
        if !Self.semverSatisfies(actual: Self.runtimeVersion, minimum: factory.minimumRuntimeVersion) {
            let msg = "Plugin \(factory.pluginId) requires runtime >= \(factory.minimumRuntimeVersion), current \(Self.runtimeVersion)"
            diagnostics[factory.pluginId] = (code: "E_VERSION_MISMATCH", message: msg)
            lock.unlock()
            NSLog("[DevicePluginRuntime] %@", msg)
            return
        }
        registeredPlugins.insert(factory.pluginId)
        lock.unlock()

        let context = DevicePluginContext()
        let caps = factory.create(context: context)
        for cap in caps {
            register(cap)
        }
        NSLog("[DevicePluginRuntime] registered factory %@ (%d capabilities)", factory.pluginId, caps.count)
    }

    // MARK: Query

    func capabilityVersion(for capabilityId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return capabilities[capabilityId]?.capabilityVersion
    }

    func listCapabilities() -> [[String: Any]] {
        lock.lock()
        let caps = Array(capabilities.values)
        let diags = diagnostics
        lock.unlock()
        return caps.map { cap in
            var entry: [String: Any] = [
                "pluginId": cap.pluginId,
                "pluginVersion": cap.pluginVersion,
                "capabilityId": cap.capabilityId,
                "capabilityVersion": cap.capabilityVersion,
                "contractDigest": contractDigest(methods: cap.methods, events: cap.events),
                "methods": cap.methods,
                "events": cap.events,
                "state": cap.state,
            ]
            if cap.state != "ready", let diag = diags[cap.capabilityId] {
                entry["diagnostics"] = ["code": diag.code, "message": diag.message]
            }
            return entry
        }
    }

    // MARK: Invoke (with timeout + cancel)

    func invoke(capabilityId: String, method: String, payload: [String: Any],
                requestId: String, timeoutMs: Int) throws -> [String: Any] {
        lock.lock()
        let cap = capabilities[capabilityId]
        lock.unlock()
        guard let cap else { throw DevicePluginError.capabilityNotFound(capabilityId) }

        let token = CancellationToken()
        lock.lock()
        activeInvocations[requestId] = token
        lock.unlock()

        defer {
            lock.lock()
            activeInvocations.removeValue(forKey: requestId)
            lock.unlock()
        }

        let timeoutWork = DispatchWorkItem { token.cancel() }
        if timeoutMs > 0 {
            DispatchQueue.global().asyncAfter(
                deadline: .now() + .milliseconds(timeoutMs),
                execute: timeoutWork
            )
        }

        do {
            let result = try cap.invoke(method: method, payload: payload, cancellation: token)
            timeoutWork.cancel()
            if token.isCancelled {
                throw DevicePluginError.cancelled(requestId)
            }
            return result
        } catch {
            timeoutWork.cancel()
            if token.isCancelled && !(error is DevicePluginError) {
                throw DevicePluginError.timeout(requestId)
            }
            throw error
        }
    }

    func invoke(capabilityId: String, method: String, payload: [String: Any]) throws -> [String: Any] {
        try invoke(capabilityId: capabilityId, method: method, payload: payload,
                   requestId: "", timeoutMs: 0)
    }

    // MARK: Cancel

    func cancelInvocation(requestId: String) {
        lock.lock()
        let token = activeInvocations[requestId]
        lock.unlock()
        token?.cancel()
    }

    // MARK: Subscribe / Event

    func subscribe(capabilityId: String, events: [String]) throws -> String {
        lock.lock()
        let cap = capabilities[capabilityId]
        lock.unlock()
        guard let cap else { throw DevicePluginError.capabilityNotFound(capabilityId) }
        guard cap.state == "ready" else { throw DevicePluginError.invalidParams("Capability \(capabilityId) is \(cap.state)") }
        guard !cap.events.isEmpty else { throw DevicePluginError.invalidParams("Capability \(capabilityId) declares no events") }
        let resolvedEvents = events.isEmpty ? cap.events : events
        let invalid = resolvedEvents.filter { !cap.events.contains($0) }
        guard invalid.isEmpty else { throw DevicePluginError.invalidParams("Events \(invalid) not declared by \(capabilityId)") }

        lock.lock()
        defer { lock.unlock() }
        let subscriptionId = "sub:\(capabilityId):\(UUID().uuidString.prefix(8))"
        subscriptions[subscriptionId] = EventSubscription(
            subscriptionId: subscriptionId, capabilityId: capabilityId, events: resolvedEvents)
        return subscriptionId
    }

    func unsubscribe(subscriptionId: String) {
        lock.lock()
        subscriptions.removeValue(forKey: subscriptionId)
        lock.unlock()
    }

    /// Called by capabilities (via DevicePluginContext) to push events to subscribed clients.
    public func emit(capabilityId: String, event: String, payload: [String: Any]) {
        lock.lock()
        let matching = subscriptions.values.filter {
            $0.capabilityId == capabilityId && ($0.events.isEmpty || $0.events.contains(event))
        }
        guard !matching.isEmpty else { lock.unlock(); return }
        eventSequence += 1
        let seq = eventSequence
        lock.unlock()

        let eventData: [String: Any] = [
            "capabilityId": capabilityId,
            "event": event,
            "sequence": seq,
            "sessionId": "",
            "payload": payload,
        ]
        // 发送可能同步重入 runtime；registry 在锁外回调，不覆盖用户代码。
        senders.send("devicePluginEvent", eventData)
    }

    // MARK: Helpers

    private static func semverSatisfies(actual: String, minimum: String) -> Bool {
        let aParts = actual.split(separator: ".").compactMap { Int($0) }
        let mParts = minimum.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(aParts.count, mParts.count) {
            let a = i < aParts.count ? aParts[i] : 0
            let m = i < mParts.count ? mParts[i] : 0
            if a != m { return a > m }
        }
        return true
    }

    private func contractDigest(methods: [String], events: [String]) -> String {
        let input = (methods.sorted() + events.sorted()).joined(separator: ",")
        var hash: UInt64 = 5381
        for c in input.utf8 { hash = hash &* 33 &+ UInt64(c) }
        return String(hash, radix: 16)
    }
}

// MARK: - Device Plugin Context

/// Passed to capabilities that need to emit events.
public final class DevicePluginContext {
    public func emit(capabilityId: String, event: String, payload: [String: Any] = [:]) {
        DevicePluginRuntime.shared.emit(capabilityId: capabilityId, event: event, payload: payload)
    }
}
