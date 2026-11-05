import Foundation
import Security

/// Manages remote server connection config: persistence, TTL, and auto-reconnect.
///
/// When a registered App scheme URL (`facet://connect?host=…&pairCode=…&ttl=…`,
/// or an integrating App's custom route) is received:
/// 1. Parse and validate parameters
/// 2. Persist config metadata to UserDefaults and token to Keychain
/// 3. Start/restart the WebSocketClient connection
///
/// On app launch, checks for persisted config and auto-connects if TTL hasn't expired.
final class RemoteConnectionManager {
    static let shared = RemoteConnectionManager()

    private let defaultsKey = "facet_remote_connection"
    private var client: WebSocketClient?
    private var expiryTimer: Timer?
    private var connectTimeoutTimer: Timer?

    /// Seconds to wait for remote connection before falling back to local mode.
    static let connectTimeout: TimeInterval = 10

    private init() {}

    /// Stored connection config.
    struct Config: Codable {
        let host: String
        let port: Int
        let pairCode: String?
        let relayToken: String?
        let expiresAt: Date
        let wsScheme: String?
        let basePath: String?
    }

    private struct PersistedConfig: Codable {
        let host: String
        let port: Int
        let expiresAt: Date
        let wsScheme: String?
        let basePath: String?
    }

    // MARK: - Public API

    /// Handle a Remote Launch URL forwarded by the integrating App's scheme handler.
    func handleURL(_ url: URL) {
        let now = Date()
        guard let config = Self.parseRemoteURL(url, now: now) else {
            log("handleURL: invalid Remote Launch URL or missing required parameters")
            return
        }
        Facet.stopLocalIfRunning()
        saveConfig(config)
        connectWith(config: config, showFailureToast: true)

        EventStore.shared.record("facet.remote.configured", params: [
            "host": config.host,
            "port": config.port,
            "ttl": config.expiresAt.timeIntervalSince(now),
            "expiresAt": config.expiresAt.timeIntervalSince1970
        ])
    }

    static func parseRemoteURL(_ url: URL, now: Date = Date()) -> Config? {
        guard let scheme = url.scheme, !scheme.isEmpty,
              let routeHost = url.host, !routeHost.isEmpty else { return nil }
        let params = url.queryParams
        guard let host = params["host"], !host.isEmpty,
              let pairCode = params["pairCode"], !pairCode.isEmpty,
              let ttlString = params["ttl"], let ttl = TimeInterval(ttlString), ttl > 0,
              let portString = params["port"], let port = Int(portString), (1...65_535).contains(port) else {
            return nil
        }
        return Config(
            host: host,
            port: port,
            pairCode: pairCode,
            relayToken: nil,
            expiresAt: now.addingTimeInterval(ttl),
            wsScheme: params["wsScheme"],
            basePath: params["basePath"]
        )
    }

    /// Called on app launch. Checks for persisted config and auto-connects if valid.
    func checkAndReconnect() {
        guard let config = loadConfig() else { return }

        if config.expiresAt <= Date() {
            // TTL expired — clear config and don't connect
            clearConfig()
            EventStore.shared.record("facet.remote.expired", params: [
                "host": config.host,
                "expiredAt": config.expiresAt.timeIntervalSince1970
            ])
            return
        }

        connectWith(config: config, showFailureToast: false)
        EventStore.shared.record("facet.remote.reconnected", params: [
            "host": config.host,
            "remainingTTL": config.expiresAt.timeIntervalSince(Date())
        ])
    }

    /// Explicitly connect to a remote server (programmatic API).
    func connect(host: String, port: Int, pairCode: String, ttl: TimeInterval, wsScheme: String? = nil, basePath: String? = nil) {
        let expiresAt = Date().addingTimeInterval(ttl)
        let config = Config(host: host, port: port, pairCode: pairCode, relayToken: nil, expiresAt: expiresAt, wsScheme: wsScheme, basePath: basePath)
        saveConfig(config)
        connectWith(config: config, showFailureToast: true)
    }

    /// Disconnect and clear persisted config.
    func disconnect() {
        stopClient()
        clearConfig()
        EventStore.shared.record("facet.remote.disconnected", params: [:])
    }

    /// Whether a remote connection is currently active (WS actually open, not just client created).
    var isConnected: Bool {
        return client?.isConnected ?? false
    }

    // MARK: - Internal

    private func connectWith(config: Config, showFailureToast: Bool) {
        stopClient()

        guard let wsClient = WebSocketClient(
            host: config.host,
            port: config.port,
            pairCode: config.pairCode,
            relayToken: config.relayToken,
            sdkVersion: 1,
            wsScheme: config.wsScheme,
            basePath: config.basePath
        ) else {
            clearConfig()
            EventStore.shared.record("facet.remote.invalidConfig", params: [
                "host": config.host,
                "port": config.port
            ])
            if showFailureToast {
                ConnectionToast.showRemoteFailure(host: config.host)
            }
            try? Facet.resumeLocal()
            return
        }
        wsClient.onRelayTokenReceived = { [weak self] relayToken in
            guard let self = self else { return }
            let updated = Config(host: config.host, port: config.port, pairCode: nil, relayToken: relayToken, expiresAt: config.expiresAt, wsScheme: config.wsScheme, basePath: config.basePath)
            self.saveConfig(updated)
        }
        wsClient.onAuthenticationRejected = { [weak self, weak wsClient] code, reason in
            DispatchQueue.main.async { [weak self, weak wsClient] in
                guard let self = self,
                      let wsClient = wsClient,
                      self.client === wsClient else { return }
                EventStore.shared.record("facet.remote.credentialsCleared", params: [
                    "host": config.host,
                    "port": config.port,
                    "code": code,
                    "reason": reason
                ])
                self.stopClient()
                self.clearConfig()
                if code != RemoteConnectionClosePolicy.userDisconnected {
                    ConnectionToast.showRemoteFailure(host: config.host)
                }
                try? Facet.resumeLocal()
            }
        }
        wsClient.onConnectionChange = { [weak self] connected in
            if connected {
                // Remote connected — cancel timeout
                self?.connectTimeoutTimer?.invalidate()
                self?.connectTimeoutTimer = nil
                EventStore.shared.record("facet.remote.connected", params: ["host": config.host])
                // Don't stop local server here - let the server handle eviction via local-over-relay priority
                // When server detects both local and relay with same stableDeviceId, it will close relay with 4001
            } else {
                EventStore.shared.record("facet.remote.disconnected", params: ["host": config.host])
            }
        }
        self.client = wsClient
        wsClient.start()

        scheduleConnectTimeout(config: config, showFailureToast: showFailureToast)
        scheduleExpiryCheck(config: config)
    }

    private func stopClient() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = nil
        client?.stop()
        client = nil
    }

    // MARK: - Connect Timeout

    private func scheduleConnectTimeout(config: Config, showFailureToast: Bool) {
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = Timer.scheduledTimer(withTimeInterval: Self.connectTimeout, repeats: false) { [weak self] _ in
            self?.onConnectTimeout(config: config, showFailureToast: showFailureToast)
        }
    }

    private func onConnectTimeout(config: Config, showFailureToast: Bool) {
        connectTimeoutTimer = nil
        // If not actually connected after timeout, give up remote and fall back to local
        guard let client = client, !client.isConnected else { return }
        EventStore.shared.record("facet.remote.connectTimeout", params: [
            "host": config.host,
            "port": config.port,
            "timeoutSeconds": Self.connectTimeout
        ])
        stopClient()
        if showFailureToast {
            ConnectionToast.showRemoteFailure(host: config.host)
        }
        try? Facet.resumeLocal()
    }

    // MARK: - TTL Expiry

    private func scheduleExpiryCheck(config: Config) {
        expiryTimer?.invalidate()
        let remaining = config.expiresAt.timeIntervalSince(Date())
        guard remaining > 0 else {
            onExpired()
            return
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            self?.onExpired()
        }
    }

    private func onExpired() {
        stopClient()
        clearConfig()
        EventStore.shared.record("facet.remote.expired", params: [:])
        // Fall back to local mode
        try? Facet.resumeLocal()
    }

    // MARK: - Persistence

    private func saveConfig(_ config: Config) {
        RemoteTokenStore.save(config.relayToken ?? "")
        let persisted = PersistedConfig(host: config.host, port: config.port, expiresAt: config.expiresAt, wsScheme: config.wsScheme, basePath: config.basePath)
        if let data = try? JSONEncoder().encode(persisted) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func loadConfig() -> Config? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        let relayToken = RemoteTokenStore.load()

        if let persisted = try? JSONDecoder().decode(PersistedConfig.self, from: data) {
            return Config(
                host: persisted.host,
                port: persisted.port,
                pairCode: nil,
                relayToken: relayToken,
                expiresAt: persisted.expiresAt,
                wsScheme: persisted.wsScheme,
                basePath: persisted.basePath
            )
        }
        return nil
    }

    private func clearConfig() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        RemoteTokenStore.clear()
    }

    private func log(_ message: String) {
        EventStore.shared.record("facet.remote.log", params: ["message": message])
    }
}

private enum RemoteTokenStore {
    private static let service = "com.facet.sdk.remoteConnection"
    private static let account = "token"

    static func save(_ token: String) {
        clear()
        guard !token.isEmpty, let data = token.data(using: .utf8) else { return }

        var query = baseQuery()
        query[kSecValueData as String] = data
        #if os(iOS) || os(tvOS) || os(watchOS)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            EventStore.shared.record("facet.remote.tokenSaveFailed", params: ["status": status])
        }
    }

    static func load() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func baseQuery() -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

// MARK: - URL Query Parsing

private extension URL {
    var queryParams: [String: String] {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems else { return [:] }
        var dict: [String: String] = [:]
        for item in queryItems {
            dict[item.name] = item.value ?? ""
        }
        return dict
    }
}
