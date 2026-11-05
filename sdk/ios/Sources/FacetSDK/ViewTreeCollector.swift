import Foundation
#if canImport(UIKit)
import UIKit
#else
public typealias UIView = NSObject
#endif

/// Any framework implements this protocol to provide view tree collection.
/// Two-phase design: `prefetch()` triggers async collection on any thread,
/// `collectSubtree()` synchronously returns cached results on the main thread.
public protocol ViewTreeCollector: AnyObject {
    /// Stable identity used for registration, duplicate checks and diagnostics.
    var collectorID: String { get }

    /// Higher priority wins when multiple collectors recognize the same host.
    var priority: Int { get }

    var source: String { get }
    func canCollect(view: UIView) -> Bool

    /// Phase 1: Trigger async collection (called on any thread).
    /// Cache results internally, then call completion().
    func prefetch(completion: @escaping () -> Void)

    /// Phase 2: Synchronously return cached subtree (called on main thread).
    /// Frame coordinates should be relative to the container view.
    func collectSubtree(container: UIView) -> [DisplayItem]
    func renderEvidence(container: UIView) -> [String: Any]?
    func domEvidence(container: UIView) -> [String: Any]?
    func ownsNode(oid: Int) -> Bool

    /// Called when prefetchAll times out before this collector finishes.
    /// Must clear cache, set timeout flag, and increment generation counter.
    func markTimedOut()

    /// Get detail for a virtual node by its backend oid.
    func detail(oid: Int, completion: @escaping ([String: Any]?) -> Void)

    /// Capture screenshot of a virtual node by its backend oid.
    func screenshot(oid: Int, completion: @escaping (String?) -> Void)

    /// Hit test at screen-logical coordinates within the framework's rendering.
    func hitTest(x: Double, y: Double, completion: @escaping ([String: Any]?) -> Void)

    /// Highlight a virtual node by its backend oid.
    func highlight(oid: Int, durationMs: Int, completion: @escaping (Bool) -> Void)

    /// Declares which operations this collector supports.
    /// Standard keys: "tree", "detail", "screenshot", "hitTest", "highlight".
    func capabilities() -> [String]

    /// Called when the collector is being torn down. Release resources here.
    func dispose()
}

public extension ViewTreeCollector {
    var collectorID: String { source }
    var priority: Int { 0 }
    func renderEvidence(container: UIView) -> [String: Any]? { nil }
    func domEvidence(container: UIView) -> [String: Any]? { nil }
    func ownsNode(oid: Int) -> Bool { false }
    func detail(oid: Int, completion: @escaping ([String: Any]?) -> Void) { completion(nil) }
    func screenshot(oid: Int, completion: @escaping (String?) -> Void) { completion(nil) }
    func hitTest(x: Double, y: Double, completion: @escaping ([String: Any]?) -> Void) { completion(nil) }
    func highlight(oid: Int, durationMs: Int, completion: @escaping (Bool) -> Void) { completion(false) }
    func capabilities() -> [String] { ["tree"] }
    func dispose() {}
}

public final class CollectorRegistry {
    public enum RegistrationError: Error, Equatable {
        case blankID
        case duplicateIDs([String])
    }

    public static let shared = CollectorRegistry()
    private var collectors: [ViewTreeCollector] = []
    private let lock = NSLock()

    init() {}

    public func register(_ collector: ViewTreeCollector) {
        do {
            try registerAll([collector])
        } catch {
            assertionFailure("Collector registration failed: \(error)")
        }
    }

    public func registerAll(_ incoming: [ViewTreeCollector]) throws {
        guard !incoming.isEmpty else { return }
        let incomingIDs = incoming.map(\.collectorID)
        guard incomingIDs.allSatisfy({ !$0.isEmpty }) else { throw RegistrationError.blankID }
        let duplicatesInBatch = duplicateIDs(incomingIDs)
        guard duplicatesInBatch.isEmpty else { throw RegistrationError.duplicateIDs(duplicatesInBatch) }
        lock.lock()
        defer { lock.unlock() }
        let existingIDs = Set(collectors.map(\.collectorID))
        let duplicates = Array(Set(incomingIDs.filter(existingIDs.contains))).sorted()
        guard duplicates.isEmpty else { throw RegistrationError.duplicateIDs(duplicates) }
        collectors.append(contentsOf: incoming)
    }

    public func unregister(_ collector: ViewTreeCollector) {
        lock.lock()
        defer { lock.unlock() }
        collectors.removeAll { $0 === collector }
    }

    var hasCollectors: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !collectors.isEmpty
    }

    func collector(for view: UIView) -> ViewTreeCollector? {
        lock.lock()
        let snapshot = collectors
        lock.unlock()
        let matches = snapshot.filter { $0.canCollect(view: view) }
        guard let highestPriority = matches.map(\.priority).max() else { return nil }
        let winners = matches.filter { $0.priority == highestPriority }
        return winners.count == 1 ? winners[0] : nil
    }

    func collector(forID collectorID: String) -> ViewTreeCollector? {
        lock.lock()
        defer { lock.unlock() }
        return collectors.first { $0.collectorID == collectorID }
    }

    func collector(forSource source: String, oid: Int? = nil) -> ViewTreeCollector? {
        lock.lock()
        let matches = collectors.filter { $0.source == source }
        lock.unlock()
        if matches.count == 1 { return matches[0] }
        guard let oid else { return nil }
        let owners = matches.filter { $0.ownsNode(oid: oid) }
        return owners.count == 1 ? owners[0] : nil
    }

    /// Dispose all registered collectors and clear the registry.
    public func dispose() {
        lock.lock()
        let all = collectors
        collectors = []
        lock.unlock()
        for c in all {
            c.dispose()
        }
    }

    func prefetchAll(timeout: TimeInterval = 3.0, completion: @escaping () -> Void) {
        lock.lock()
        let allCollectors = collectors
        lock.unlock()

        guard !allCollectors.isEmpty else {
            completion()
            return
        }

        let group = DispatchGroup()
        var completedCollectors = Set<ObjectIdentifier>()
        let completedLock = NSLock()

        for c in allCollectors {
            group.enter()
            c.prefetch {
                completedLock.lock()
                completedCollectors.insert(ObjectIdentifier(c))
                completedLock.unlock()
                group.leave()
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let result = group.wait(timeout: .now() + timeout)
            if result == .timedOut {
                completedLock.lock()
                let completed = completedCollectors
                completedLock.unlock()
                for c in allCollectors where !completed.contains(ObjectIdentifier(c)) {
                    c.markTimedOut()
                }
            }
            completion()
        }
    }

    private func duplicateIDs(_ values: [String]) -> [String] {
        Dictionary(grouping: values, by: { $0 })
            .filter { $0.value.count > 1 }
            .map(\.key)
            .sorted()
    }
}

// MARK: - KnownFrameworkDetector

struct KnownFrameworkHint {
    let name: String
    let packageName: String
}

enum KnownFrameworkDetector {
    private static let hints: [(classNames: [String], hint: KnownFrameworkHint)] = [
        (["FlutterView"], KnownFrameworkHint(name: "Flutter", packageName: "facet_flutter")),
        (["RCTRootView"], KnownFrameworkHint(name: "ReactNative", packageName: "facet_rn")),
        (["WKWebView"], KnownFrameworkHint(name: "WebView", packageName: "FacetWebViewCollector")),
        (["_UIHostingView"], KnownFrameworkHint(name: "SwiftUI", packageName: "FacetSwiftUICollector")),
    ]

    #if canImport(UIKit)
    static func detect(_ view: UIView) -> KnownFrameworkHint? {
        let className = String(describing: type(of: view))
        for entry in hints {
            if entry.classNames.contains(className) {
                return entry.hint
            }
        }
        return nil
    }
    #endif
}
