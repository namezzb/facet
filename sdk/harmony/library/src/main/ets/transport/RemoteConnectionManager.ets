import { preferences } from '@kit.ArkData';
import { Context } from '@kit.AbilityKit';
import { CLOSE_USER_DISCONNECTED, WebSocketClient } from './WebSocketClient';
import { EventStore, Params } from '../EventStore';
import { ConnectionToast } from '../ConnectionToast';
import { SecureTokenStore } from './SecureTokenStore';
import { FacetBuiltinPlugin, allBuiltinPlugins, normalizeBuiltinPlugins } from '../plugins/BuiltinPlugin';

const PREFS_NAME = 'facet_remote_connection';
const KEY_HOST = 'host';
const KEY_PORT = 'port';
const KEY_EXPIRES_AT = 'expiresAt';
const LEGACY_KEY_RELAY_TOKEN = 'relayToken';
const KEY_WS_SCHEME = 'wsScheme';
const KEY_BASE_PATH = 'basePath';
const CONNECT_TIMEOUT_MS = 10000;

interface RemoteConfig {
  host: string;
  port: number;
  pairCode: string | null;
  relayToken: string | null;
  expiresAt: number;
  wsScheme: string | null;
  basePath: string | null;
}

/**
 * Parse a query string (everything after '?') into a map of key-value pairs.
 * ArkTS does not provide the URL / URLSearchParams classes, so we do it manually.
 */
function parseQueryParams(query: string): Map<string, string> {
  const result = new Map<string, string>();
  if (query.length === 0) {
    return result;
  }
  const pairs = query.split('&');
  for (let i = 0; i < pairs.length; i++) {
    const pair = pairs[i];
    const eqIdx = pair.indexOf('=');
    if (eqIdx < 0) {
      result.set(pair, '');
    } else {
      const key = pair.substring(0, eqIdx);
      const rawValue = pair.substring(eqIdx + 1);
      // Values are percent-encoded by the web (URLSearchParams), e.g. basePath '/x' → '%2Fx'.
      let value = rawValue;
      try {
        value = decodeURIComponent(rawValue);
      } catch (_) {
        // Malformed escape — keep the raw value rather than dropping the pair.
      }
      result.set(key, value);
    }
  }
  return result;
}

export class RemoteConnectionManager {
  private static instance: RemoteConnectionManager | null = null;

  private context: Context;
  private client: WebSocketClient | null = null;
  private builtInPlugins: FacetBuiltinPlugin[] = allBuiltinPlugins();

  configureBuiltinPlugins(selected: FacetBuiltinPlugin[]): void {
    this.builtInPlugins = normalizeBuiltinPlugins(selected);
  }
  private expiryTimer: number = -1;
  private connectTimeoutTimer: number = -1;
  private onFallbackToLocal: (() => void) | null = null;

  private constructor(context: Context) {
    this.context = context;
  }

  static getInstance(context: Context): RemoteConnectionManager {
    if (!RemoteConnectionManager.instance) {
      RemoteConnectionManager.instance = new RemoteConnectionManager(context);
    }
    return RemoteConnectionManager.instance;
  }

  setFallbackToLocal(callback: () => void): void {
    this.onFallbackToLocal = callback;
  }

  /**
   * 往已建立的远程腿推一条 SDK 事件；没连过远程就是彻底的 no-op。
   *
   * **静态而不是实例方法**：调用方（`Facet.emitSdkEvent`）站在触摸回调里，手上没有
   * `Context`，而 `getInstance(context)` 要一个。为了推一条事件去造一个从未用过的
   * 单例是本末倒置 —— 没连过远程时这里应该什么都不发生。
   */
  static broadcastEventIfConnected(eventName: string, data: Object): void {
    RemoteConnectionManager.instance?.client?.broadcastEvent(eventName, data);
  }

  get isConnected(): boolean {
    return this.client?.isConnected ?? false;
  }

  async handleUri(url: string): Promise<void> {
    // Parse facet://connect?host=...&pairCode=...&ttl=...&port=...
    // Manual parsing since ArkTS has no URL class.

    // Check protocol
    if (!url.startsWith('facet://connect')) {
      return;
    }

    // Extract query string
    const qIdx = url.indexOf('?');
    if (qIdx < 0) {
      return;
    }
    const queryStr = url.substring(qIdx + 1);
    const qp = parseQueryParams(queryStr);

    const host = qp.get('host') ?? '';
    const pairCode = qp.get('pairCode') ?? '';
    const ttlStr = qp.get('ttl') ?? '';
    const portStr = qp.get('port') ?? '49170';
    const port = parseInt(portStr) || 49170;

    if (host.length === 0 || pairCode.length === 0 || ttlStr.length === 0) {
      return;
    }

    const ttl = parseInt(ttlStr);
    if (isNaN(ttl)) {
      return;
    }

    const wsScheme = qp.get('wsScheme') ?? null;
    const basePath = qp.get('basePath') ?? null;

    const expiresAt = Date.now() + ttl * 1000;
    const config: RemoteConfig = {
      host: host,
      port: port,
      pairCode: pairCode,
      relayToken: null,
      expiresAt: expiresAt,
      wsScheme: wsScheme,
      basePath: basePath,
    };

    await this.saveConfig(config);
    this.connectWith(config);

    EventStore.shared().record('facet.remote.configured',
      Params.of('host', host).and('port', port).and('ttl', ttl).and('expiresAt', expiresAt));
  }

  async connect(host: string, port: number, pairCode: string, ttlSeconds: number): Promise<void> {
    const expiresAt = Date.now() + ttlSeconds * 1000;
    const config: RemoteConfig = {
      host: host,
      port: port,
      pairCode: pairCode,
      relayToken: null,
      expiresAt: expiresAt,
      wsScheme: null,
      basePath: null,
    };
    await this.saveConfig(config);
    this.connectWith(config);
  }

  async disconnect(): Promise<void> {
    this.stopClient();
    await this.clearConfig();
    EventStore.shared().record('facet.remote.disconnected');
  }

  async checkAndReconnect(): Promise<boolean> {
    const config = await this.loadConfig();
    if (!config) return false;

    if (Date.now() >= config.expiresAt) {
      await this.clearConfig();
      EventStore.shared().record('facet.remote.expired', Params.of('host', config.host));
      return false;
    }

    this.connectWith(config);
    EventStore.shared().record('facet.remote.reconnecting',
      Params.of('host', config.host).and('remainingTTL', config.expiresAt - Date.now()));
    return false; // Caller should still start local mode
  }

  private connectWith(config: RemoteConfig): void {
    this.stopClient();

    const client = new WebSocketClient(
      this.context,
      config.host,
      config.port,
      config.pairCode,
      config.relayToken,
      1,
      this.builtInPlugins,
      config.wsScheme,
      config.basePath,
    );

    client.onRelayTokenReceived = async (token: string) => {
      const updated: RemoteConfig = {
        host: config.host,
        port: config.port,
        pairCode: null,
        relayToken: token,
        expiresAt: config.expiresAt,
        wsScheme: config.wsScheme,
        basePath: config.basePath,
      };
      await this.saveConfig(updated);
    };

    client.onAuthenticationRejected = (code: number, reason: string) => {
      if (this.client !== client) return;

      EventStore.shared().record('facet.remote.credentialsCleared',
        Params.of('host', config.host).and('port', config.port).and('code', code).and('reason', reason));
      this.stopClient();
      this.clearConfig().catch((error: Error) => {
        EventStore.shared().record('facet.remote.credentialsClearFailed',
          Params.of('host', config.host).and('error', error.message));
      });
      if (code !== CLOSE_USER_DISCONNECTED) {
        ConnectionToast.showRemoteFailure(config.host);
      }
      this.onFallbackToLocal?.();
    };

    client.onConnectionChange = (connected: boolean) => {
      if (connected) {
        this.clearConnectTimeout();
        EventStore.shared().record('facet.remote.connected', Params.of('host', config.host));
      } else {
        EventStore.shared().record('facet.remote.disconnected', Params.of('host', config.host));
      }
    };

    this.client = client;
    client.start();

    this.scheduleConnectTimeout();
    this.scheduleExpiryCheck(config);
  }

  private stopClient(): void {
    this.clearExpiryTimer();
    this.clearConnectTimeout();
    this.client?.stop();
    this.client = null;
  }

  private scheduleConnectTimeout(): void {
    this.clearConnectTimeout();
    this.connectTimeoutTimer = setTimeout(() => {
      this.connectTimeoutTimer = -1;
      if (this.client && !this.client.isConnected) {
        EventStore.shared().record('facet.remote.connectTimeout', Params.of('timeoutMs', CONNECT_TIMEOUT_MS));
        this.stopClient();
        this.onFallbackToLocal?.();
      }
    }, CONNECT_TIMEOUT_MS);
  }

  private clearConnectTimeout(): void {
    if (this.connectTimeoutTimer >= 0) {
      clearTimeout(this.connectTimeoutTimer);
      this.connectTimeoutTimer = -1;
    }
  }

  private scheduleExpiryCheck(config: RemoteConfig): void {
    this.clearExpiryTimer();
    const remaining = config.expiresAt - Date.now();
    if (remaining <= 0) {
      this.onExpired();
      return;
    }
    this.expiryTimer = setTimeout(() => {
      this.expiryTimer = -1;
      this.onExpired();
    }, remaining);
  }

  private clearExpiryTimer(): void {
    if (this.expiryTimer >= 0) {
      clearTimeout(this.expiryTimer);
      this.expiryTimer = -1;
    }
  }

  private async onExpired(): Promise<void> {
    this.stopClient();
    await this.clearConfig();
    EventStore.shared().record('facet.remote.expired');
    this.onFallbackToLocal?.();
  }

  private async saveConfig(config: RemoteConfig): Promise<void> {
    const store = await preferences.getPreferences(this.context, PREFS_NAME);
    const token = config.relayToken ?? '';
    const tokenStored = await SecureTokenStore.save(token);
    if (!tokenStored && token.length > 0) {
      await store.clear();
      await store.flush();
      EventStore.shared().record('facet.remote.tokenPersistenceSkipped',
        Params.of('reason', 'secureStoreUnavailable'));
      return;
    }
    // Rewrite metadata so any pre-secure-store plaintext token is removed.
    await store.clear();
    await store.put(KEY_HOST, config.host);
    await store.put(KEY_PORT, config.port);
    await store.put(KEY_EXPIRES_AT, config.expiresAt);
    await store.put(KEY_WS_SCHEME, config.wsScheme ?? '');
    await store.put(KEY_BASE_PATH, config.basePath ?? '');
    await store.flush();
  }

  private async loadConfig(): Promise<RemoteConfig | null> {
    const store = await preferences.getPreferences(this.context, PREFS_NAME);
    if (await store.has(LEGACY_KEY_RELAY_TOKEN)) {
      await store.delete(LEGACY_KEY_RELAY_TOKEN);
      await store.flush();
    }
    const host = await store.get(KEY_HOST, '') as string;
    if (!host) return null;

    const loadedPort = await store.get(KEY_PORT, 49170) as number;
    const loadedToken = await SecureTokenStore.load();
    const loadedExpires = await store.get(KEY_EXPIRES_AT, 0) as number;
    const loadedWsScheme = (await store.get(KEY_WS_SCHEME, '') as string) || null;
    const loadedBasePath = (await store.get(KEY_BASE_PATH, '') as string) || null;

    const config: RemoteConfig = {
      host: host,
      port: loadedPort,
      pairCode: null,
      relayToken: loadedToken,
      expiresAt: loadedExpires,
      wsScheme: loadedWsScheme,
      basePath: loadedBasePath,
    };
    return config;
  }

  private async clearConfig(): Promise<void> {
    const store = await preferences.getPreferences(this.context, PREFS_NAME);
    await store.clear();
    await store.flush();
    await SecureTokenStore.clear();
  }
}
