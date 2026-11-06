import { randomUUID } from 'node:crypto';
import WebSocket from 'ws';
import { FacetError } from '../../contracts/errors.js';
import { decodeSdkIdentity, sdkReadMethods, type ReadOptions, type SdkIdentity, type SdkReadMethod } from '../../contracts/sdk.js';
import type { SdkMessage } from '../../contracts/streams.js';

export interface SdkOptions {
  url: string;
  expectedApp?: string;
  enableInput?: boolean;
  enableCapabilities?: boolean;
  enableMedia?: boolean;
  enableDebug?: boolean;
  connectTimeoutMs?: number;
  requestTimeoutMs?: number;
  maxPending?: number;
  maxPayloadBytes?: number;
}
interface Pending {
  finish(error?: Error, result?: unknown): void;
}
function record(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}
function positive(value: number, name: string): number {
  if (!Number.isSafeInteger(value) || value <= 0) throw new FacetError('E_CONFIG', `${name} must be a positive integer`);
  return value;
}

/** Owns one connection epoch. Reconnection creates a new instance; pending requests are never replayed. */
export class SdkSocket {
  readonly sessionId = randomUUID();
  private socket?: WebSocket;
  private info?: SdkIdentity;
  private nextTag = 1;
  private readonly pending = new Map<number, Pending>();
  private readonly timeout: number;
  private readonly connectTimeout: number;
  private readonly maxPending: number;
  private readonly maxPayload: number;
  private closed = false;
  private readonly listeners = new Set<(message: SdkMessage) => void>();
  private readonly listenerCleanup = new Set<() => void>();

  constructor(private readonly options: SdkOptions) {
    const url = new URL(options.url);
    if (!['ws:', 'wss:'].includes(url.protocol) || url.username || url.password || url.hash) {
      throw new FacetError('E_CONFIG', 'Expected ws/wss endpoint without embedded credentials or fragment');
    }
    this.timeout = positive(options.requestTimeoutMs ?? 10000, 'requestTimeoutMs');
    this.connectTimeout = positive(options.connectTimeoutMs ?? 3000, 'connectTimeoutMs');
    this.maxPending = positive(options.maxPending ?? 32, 'maxPending');
    this.maxPayload = positive(options.maxPayloadBytes ?? 32 * 1024 * 1024, 'maxPayloadBytes');
  }

  async connect(signal: AbortSignal): Promise<void> {
    if (this.socket || this.closed) throw new FacetError('E_SDK_LIFETIME', 'Create a new instance to reconnect');
    if (signal.aborted) throw new FacetError('E_CANCELLED', 'Connection cancelled before dispatch');
    const ws = this.socket = new WebSocket(this.options.url, { handshakeTimeout: this.connectTimeout, maxPayload: this.maxPayload, perMessageDeflate: false });
    ws.on('error', error => this.rejectAll(new FacetError('E_SDK_SOCKET', error.message)));
    ws.on('close', () => {
      this.rejectAll(new FacetError('E_SDK_CLOSED', 'SDK connection closed'));
      this.emit({ kind: 'closed', sessionId: this.sessionId, receivedAt: new Date().toISOString(), reason: 'SDK connection closed' });
      for (const dispose of [...this.listenerCleanup]) dispose();
    });
    ws.on('message', (data, binary) => {
      if (binary) {
        const bytes = Array.isArray(data) ? Buffer.concat(data) : Buffer.from(data as ArrayBuffer);
        this.emit({ kind: 'binary', sessionId: this.sessionId, receivedAt: new Date().toISOString(), bytes });
        return;
      }
      try {
        const message: unknown = JSON.parse(data.toString());
        if (!record(message)) throw new Error('Expected an object');
        if (message.type === 'event') {
          if (typeof message.event !== 'string' || !message.event || !Object.hasOwn(message, 'data')) throw new Error('Invalid SDK event envelope');
          this.emit({ kind: 'event', sessionId: this.sessionId, receivedAt: new Date().toISOString(), name: message.event, data: message.data });
          return;
        }
        if (message.type !== 'response' || !Number.isSafeInteger(message.tag)) throw new Error('Invalid response envelope');
        const request = this.pending.get(message.tag as number);
        if (!request) return; // Late response after timeout/cancellation.
        if (message.error !== undefined) {
          if (!record(message.error) || typeof message.error.code !== 'string' || typeof message.error.message !== 'string') throw new Error('Invalid SDK error');
          request.finish(new FacetError(message.error.code, message.error.message, record(message.error.context) ? message.error.context : {}));
        } else {
          if (!Object.hasOwn(message, 'result')) throw new Error('Missing response result');
          request.finish(undefined, message.result);
        }
      } catch (error) {
        this.rejectAll(new FacetError('E_SDK_PROTOCOL', error instanceof Error ? error.message : String(error)));
        ws.terminate();
      }
    });
    await new Promise<void>((resolve, reject) => {
      const finish = (error?: Error) => {
        ws.off('open', opened); ws.off('error', failed); ws.off('close', closed);
        signal.removeEventListener('abort', aborted);
        error ? reject(error) : resolve();
      };
      const opened = () => finish();
      const failed = (error: Error) => finish(new FacetError('E_SDK_CONNECT', error.message));
      const closed = () => finish(new FacetError('E_SDK_CLOSED', 'SDK closed before connection became ready'));
      const aborted = () => { finish(new FacetError('E_CANCELLED', 'SDK connection cancelled')); ws.terminate(); };
      ws.once('open', opened); ws.once('error', failed); ws.once('close', closed);
      signal.addEventListener('abort', aborted, { once: true });
      if (signal.aborted) aborted();
    });
    this.info = decodeSdkIdentity(await this.read('getDeviceInfo', {}, { signal }));
    if (this.options.expectedApp && this.info.appBundleId !== this.options.expectedApp) throw new FacetError('E_TARGET_MISMATCH', 'SDK belongs to another app');
  }

  describe() {
    if (!this.info) throw new FacetError('E_SDK_IDENTITY', 'SDK identity is not available');
    return { sessionId: this.sessionId, connected: !this.closed && this.socket?.readyState === WebSocket.OPEN, pending: this.pending.size, identity: structuredClone(this.info) };
  }

  listen(listener: (message: SdkMessage) => void, lifetime: AbortSignal, filter: { binary?: boolean; names?: readonly string[]; excludeNames?: readonly string[] } = {}): void {
    filter = structuredClone(filter);
    lifetime.throwIfAborted();
    if (this.closed || this.socket?.readyState !== WebSocket.OPEN) throw new FacetError('E_SDK_CLOSED', 'SDK connection is not ready');
    if (this.listeners.size >= 16) throw new FacetError('E_SDK_LISTENERS', 'SDK listener limit reached');
    const wrapped = (message: SdkMessage) => {
      if (message.kind === 'binary' && !filter.binary) return;
      if (message.kind === 'event' && (filter.names && !filter.names.includes(message.name) || filter.excludeNames?.includes(message.name))) return;
      listener(structuredClone(message));
    };
    const dispose = () => { this.listeners.delete(wrapped); this.listenerCleanup.delete(dispose); lifetime.removeEventListener('abort', dispose); };
    this.listeners.add(wrapped); this.listenerCleanup.add(dispose);
    lifetime.addEventListener('abort', dispose, { once: true });
  }

  private emit(message: SdkMessage): void {
    for (const listener of this.listeners) {
      try { listener(message); } catch { /* A consumer cannot terminate the shared SDK/RPC connection. */ }
    }
  }

  async read(method: SdkReadMethod, params: Record<string, unknown> = {}, options: ReadOptions = {}): Promise<unknown> {
    if (!sdkReadMethods.includes(method)) throw new FacetError('E_SDK_METHOD', 'Method is outside the read-only contract');
    return this.request(method, params, options, false);
  }

  /** Private adapter surface, never published as an unguarded runtime service. */
  input(params: Record<string, unknown>, options: ReadOptions): Promise<unknown> {
    if (!this.options.enableInput) throw new FacetError('E_SDK_READ_ONLY', 'Input is not enabled in this profile');
    return this.request('inputCommand', params, options, true);
  }

  invokeCapability(params: Record<string, unknown>, options: ReadOptions): Promise<unknown> {
    if (!this.options.enableCapabilities) throw new FacetError('E_SDK_READ_ONLY', 'Native capabilities are not enabled');
    return this.request('devicePluginInvoke', params, options, true);
  }

  media(method: 'startLiveView' | 'stopLiveView' | 'requestKeyframe', params: Record<string, unknown>, options: ReadOptions): Promise<unknown> {
    if (!this.options.enableMedia) throw new FacetError('E_SDK_READ_ONLY', 'Media control is not enabled');
    return this.request(method, params, options, true);
  }

  debug(method: 'setDebugLease' | 'releaseDebugLease' | 'handleDebugWatcher' | 'setDesignMode' | 'setWindowSecureBypass' | 'setTouchVisualizer' | 'setConsoleCapture', params: Record<string, unknown>, options: ReadOptions): Promise<unknown> {
    if (!this.options.enableDebug) throw new FacetError('E_SDK_READ_ONLY', 'Debug control is not enabled');
    return this.request(method, params, options, true);
  }

  private async request(method: string, params: Record<string, unknown>, options: ReadOptions, write: boolean): Promise<unknown> {
    if (options.signal?.aborted) throw new FacetError('E_CANCELLED', 'SDK read cancelled before dispatch');
    const ws = this.socket;
    if (this.closed || ws?.readyState !== WebSocket.OPEN) throw new FacetError('E_SDK_CLOSED', 'SDK connection is not ready');
    if (this.pending.size >= this.maxPending) throw new FacetError('E_SDK_BUSY', 'Maximum in-flight requests reached');
    const timeoutMs = positive(options.timeoutMs ?? this.timeout, 'timeoutMs');
    const tag = this.nextTag++;
    const payload = JSON.stringify({ type: 'request', method, tag, params });
    if (Buffer.byteLength(payload) > this.maxPayload) throw new FacetError('E_SDK_SIZE', 'Request exceeds payload limit');
    return new Promise((resolve, reject) => {
      let done = false;
      let dispatched = false;
      const finish = (error?: Error, result?: unknown) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        options.signal?.removeEventListener('abort', aborted);
        this.pending.delete(tag);
        if (error && write && dispatched) reject(new FacetError('E_SDK_DELIVERY_UNKNOWN', 'Request may have executed; do not automatically retry', { method, tag, cause: error.message }));
        else error ? reject(error) : resolve(result);
      };
      const aborted = () => finish(new FacetError('E_CANCELLED', 'SDK read cancelled; remote work may already have started', { method, tag }));
      const timer = setTimeout(() => finish(new FacetError('E_SDK_TIMEOUT', 'SDK read deadline exceeded', { method, tag })), timeoutMs);
      this.pending.set(tag, { finish });
      options.signal?.addEventListener('abort', aborted, { once: true });
      if (options.signal?.aborted) { aborted(); return; }
      try { dispatched = true; ws.send(payload, error => { if (error) finish(new FacetError('E_SDK_SEND', error.message)); }); }
      catch (error) { finish(new FacetError('E_SDK_SEND', String(error))); }
    });
  }

  async close(): Promise<void> {
    this.closed = true;
    this.rejectAll(new FacetError('E_SDK_CLOSED', 'SDK plugin stopped'));
    this.emit({ kind: 'closed', sessionId: this.sessionId, receivedAt: new Date().toISOString(), reason: 'SDK plugin stopped' });
    for (const dispose of [...this.listenerCleanup]) dispose();
    const ws = this.socket;
    if (!ws || ws.readyState === WebSocket.CLOSED) return;
    await new Promise<void>(resolve => {
      const timer = setTimeout(() => ws.terminate(), 250);
      ws.once('close', () => { clearTimeout(timer); resolve(); });
      ws.close();
    });
  }

  private rejectAll(error: Error): void {
    for (const pending of this.pending.values()) pending.finish(error);
  }
}
