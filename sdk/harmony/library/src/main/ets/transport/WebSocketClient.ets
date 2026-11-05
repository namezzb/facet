import { webSocket } from '@kit.NetworkKit';
import { Context } from '@kit.AbilityKit';
import { MessageCodec } from './MessageCodec';
import { WsRequest, StartLiveViewResult, StopLiveViewResult, OkResult } from './MessageTypes';
import { RequestHandler } from './RequestHandler';
import { AsyncRequestHandler } from './AsyncRequestHandler';
import { FacetConfiguration } from '../Configuration';
import { FacetBuiltinPlugin } from '../plugins/BuiltinPlugin';
import { StableDeviceId } from '../StableDeviceId';
import { EventStore, Params } from '../EventStore';
import { ConnectionToast } from '../ConnectionToast';
import { JpegLiveViewSession } from '../liveview/JpegLiveViewSession';
import { DeviceTouchEmitter } from '../DeviceTouchEmitter';
import { DevicePluginRequestHandler } from './DevicePluginRequestHandler';
import { DevicePluginRuntime } from '../DevicePluginRuntime';
import { WindowSecureBypass } from '../WindowSecureBypass';

const RECONNECT_DELAY_MS = 3000;
const CLOSE_LOCAL_PREFERRED = 4001;
export const CLOSE_USER_DISCONNECTED = 4002;
const CLOSE_AUTHENTICATION_REJECTED = 4003;

function shouldReconnectAfterClose(code: number): boolean {
  return code !== CLOSE_LOCAL_PREFERRED && code !== CLOSE_USER_DISCONNECTED && code !== CLOSE_AUTHENTICATION_REJECTED;
}

function shouldClearCredentialsAfterClose(code: number): boolean {
  return code === CLOSE_USER_DISCONNECTED || code === CLOSE_AUTHENTICATION_REJECTED;
}

export class WebSocketClient {
  private static nextDevicePluginOwnerId: number = 0;

  private context: Context;
  private host: string;
  private port: number;
  private pairCode: string | null;
  private relayToken: string | null;
  private wsScheme: string | null;
  private basePath: string | null;
  private ws: webSocket.WebSocket | null = null;
  private requestHandler: RequestHandler;
  private asyncHandler: AsyncRequestHandler;
  private handshakeComplete: boolean = false;
  private stopped: boolean = false;
  private connected: boolean = false;
  private reconnectTimer: number = -1;
  private jpegLiveViewSession: JpegLiveViewSession | null = null;
  private devicePluginOwnerId: string;

  onRelayTokenReceived: ((token: string) => void) | null = null;
  onConnectionChange: ((connected: boolean) => void) | null = null;
  onAuthenticationRejected: ((code: number, reason: string) => void) | null = null;

  constructor(
    context: Context,
    host: string,
    port: number,
    pairCode: string | null,
    relayToken: string | null,
    sdkVersion: number,
    builtInPlugins: FacetBuiltinPlugin[],
    wsScheme: string | null = null,
    basePath: string | null = null,
  ) {
    WebSocketClient.nextDevicePluginOwnerId += 1;
    this.devicePluginOwnerId = `remote:${WebSocketClient.nextDevicePluginOwnerId}`;
    this.context = context;
    this.host = host;
    this.port = port;
    this.pairCode = pairCode;
    this.relayToken = relayToken;
    this.wsScheme = wsScheme;
    this.basePath = basePath;
    this.requestHandler = new RequestHandler(context, new FacetConfiguration(
      undefined, undefined, sdkVersion, null, builtInPlugins,
    ), DeviceTouchEmitter.REMOTE_CONTROL_DEMAND);
    this.asyncHandler = new AsyncRequestHandler(
      context,
      (eventName: string, data: Object) => { this.broadcastEvent(eventName, data); },
    );
  }

  get isConnected(): boolean {
    return this.connected;
  }

  start(): void {
    this.stopped = false;
    this.handshakeComplete = this.relayToken !== null;
    this.connect();
  }

  stop(): void {
    this.stopped = true;
    DevicePluginRuntime.releaseOwner(this.devicePluginOwnerId);
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    this.jpegLiveViewSession?.stop();
    this.jpegLiveViewSession = null;
    this.requestHandler.clearDeviceTouchDemand();
    this.ws?.close();
    this.ws = null;
    this.updateConnected(false);
  }

  broadcastEvent(eventName: string, data: Object): void {
    if (!this.ws || !this.connected) return;
    const message = MessageCodec.encodeEvent(eventName, data);
    this.ws.send(message);
  }

  private connect(): void {
    if (this.stopped) return;
    if (!this.pairCode && !this.relayToken) {
      this.stopped = true;
      return;
    }

    const url = this.buildRelayUrl();
    const ws = webSocket.createWebSocket();
    this.ws = ws;

    ws.on('open', () => {
      if (this.ws !== ws) return;
      if (this.handshakeComplete) {
        this.updateConnected(true);
        EventStore.shared().record('facet.remote.connected',
          Params.of('host', this.host).and('port', this.port));
      }
    });

    ws.on('message', (err: Error, data: string | ArrayBuffer) => {
      if (this.ws !== ws) return;
      if (err) return;
      if (typeof data === 'string') {
        this.handleMessage(data);
      }
    });

    ws.on('close', (err: Error, value: webSocket.CloseResult) => {
      if (this.ws !== ws) return;
      this.ws = null;
      DevicePluginRuntime.releaseOwner(this.devicePluginOwnerId);
      this.requestHandler.clearDeviceTouchDemand();
      const code = value?.code ?? 0;
      const reason = value?.reason ?? err.message;

      if (shouldClearCredentialsAfterClose(code)) {
        this.stopped = true;
        this.updateConnected(false, false);
        EventStore.shared().record(code === CLOSE_USER_DISCONNECTED
          ? 'facet.remote.disconnectedByServer'
          : 'facet.remote.authenticationRejected',
          Params.of('host', this.host).and('port', this.port).and('code', code).and('reason', reason));
        this.onAuthenticationRejected?.(code, reason);
        return;
      }

      this.updateConnected(false);
      if (!shouldReconnectAfterClose(code)) {
        EventStore.shared().record('facet.remote.localPreferred',
          Params.of('code', code));
        this.stopped = true;
        return;
      }

      EventStore.shared().record('facet.remote.disconnected',
        Params.of('host', this.host).and('port', this.port).and('code', code));
      this.scheduleReconnect();
    });

    ws.on('error', () => {
      if (this.ws !== ws) return;
      this.ws = null;
      DevicePluginRuntime.releaseOwner(this.devicePluginOwnerId);
      this.requestHandler.clearDeviceTouchDemand();
      this.updateConnected(false);
      EventStore.shared().record('facet.remote.connectionFailed',
        Params.of('host', this.host).and('port', this.port));
      this.scheduleReconnect();
    });

    ws.connect(url);
  }

  private handleMessage(text: string): void {
    // Pair handshake
    if (!this.handshakeComplete && this.pairCode) {
      try {
        const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
        if (obj['type'] === 'pairResult') {
          const token = obj['relayToken'] as string;
          this.relayToken = token;
          this.handshakeComplete = true;
          this.onRelayTokenReceived?.(token);
          this.ws?.send('{"type":"pairAck"}');
          this.updateConnected(true);
          EventStore.shared().record('facet.remote.paired',
            Params.of('host', this.host).and('port', this.port));
          return;
        }
      } catch (_) {
        // fall through to normal handling
      }
    }

    // Normal request dispatch
    const request = MessageCodec.decodeRequest(text);
    if (!request) return;

    const rejection = this.requestHandler.rejection(request);
    if (rejection !== null) {
      this.ws?.send(rejection);
      return;
    }

    if (DevicePluginRequestHandler.supports(request.method)) {
      const requestSocket = this.ws;
      DevicePluginRequestHandler.handle(request, text, this.devicePluginOwnerId).then((response: string) => {
        if (this.ws === requestSocket) requestSocket?.send(response);
      }).catch((e: Error) => {
        if (this.ws === requestSocket) {
          requestSocket?.send(MessageCodec.encodeError(
            request.tag,
            'E_DEVICE_PLUGIN_HANDLER',
            e.message ?? String(e),
          ));
        }
      });
      return;
    }

    if (this.handleLiveViewMethod(request, text)) return;

    if (request.method === 'getScreenshot') {
      const send = (msg: string): void => { this.ws?.send(msg); };
      this.asyncHandler.handleScreenshot(send, request, text);
      return;
    }

    if (request.method === 'getViewScreenshots') {
      const send = (msg: string): void => { this.ws?.send(msg); };
      this.asyncHandler.handleViewScreenshots(send, request, text);
      return;
    }

    if (request.method === 'inputCommand') {
      const send = (msg: string): void => { this.ws?.send(msg); };
      this.asyncHandler.handleInputCommand(send, request, text);
      return;
    }

    const connection = this.ws;
    this.requestHandler.dispatch(request, text)
      .then((response: string) => { if (this.ws === connection) connection?.send(response); })
      .catch((error: Error) => {
        console.error('[FacetSDK] dispatch failed: ' + error.message);
        try {
          if (this.ws === connection) connection?.send(MessageCodec.encodeError(request.tag, 'E_INTERNAL', error.message));
        } catch (_) { }
      });
  }

  private handleLiveViewMethod(request: WsRequest, rawText: string): boolean {
    const method = request.method;
    if (method !== 'startLiveView' && method !== 'stopLiveView' &&
      method !== 'updateLiveView' && method !== 'requestKeyframe') {
      return false;
    }

    const params = MessageCodec.requestParams(rawText);

    if (method === 'startLiveView') {
      this.jpegLiveViewSession?.stop();
      this.jpegLiveViewSession = null;

      const fps = (params['fps'] as number) ?? 3;
      const quality = (params['quality'] as number) ?? 75;
      const maxSize = (params['maxSize'] as number) ?? 0;
      const sessionId = `harmony-relay-${Date.now()}`;

      const session = new JpegLiveViewSession(
        this.context, fps, quality, maxSize, sessionId,
        (eventName: string, data: Object) => {
          this.broadcastEvent(eventName, data);
        },
      );
      this.jpegLiveViewSession = session;
      session.start();

      const result: StartLiveViewResult = {
        ok: true,
        sessionId: sessionId,
        streamBackend: 'window-snapshot',
        codec: 'jpeg',
        capabilities: ['hotMaxSize'],
      };
      this.ws?.send(MessageCodec.encodeResponse(request.tag, result as Object));
    } else if (method === 'stopLiveView') {
      const framesSent = this.jpegLiveViewSession?.stop() ?? 0;
      this.jpegLiveViewSession = null;
      const result: StopLiveViewResult = { ok: true, framesSent: framesSent };
      this.ws?.send(MessageCodec.encodeResponse(request.tag, result as Object));
    } else if (method === 'updateLiveView') {
      this.jpegLiveViewSession?.updateConfig(
        params['fps'] as number | undefined,
        params['quality'] as number | undefined,
        params['maxSize'] as number | undefined,
      );
      const result: OkResult = { ok: true };
      this.ws?.send(MessageCodec.encodeResponse(request.tag, result as Object));
    } else if (method === 'requestKeyframe') {
      const result: OkResult = { ok: true };
      this.ws?.send(MessageCodec.encodeResponse(request.tag, result as Object));
    }

    return true;
  }

  private buildRelayUrl(): string {
    const stableId = StableDeviceId.getCached();
    // Mirror iOS/Android: wsScheme overrides, else wss on 443, else ws. basePath prefixes the path.
    // wsScheme 是外部输入（配对 URL / 配置），限定白名单，非 ws/wss 一律回落到按端口的默认值，
    // 避免拼出畸形/意外协议的 URL。
    const fallbackScheme = this.port === 443 ? 'wss' : 'ws';
    const scheme = this.wsScheme === 'ws' || this.wsScheme === 'wss' ? this.wsScheme : fallbackScheme;
    const base = this.basePath ?? '';
    let url = `${scheme}://${this.host}:${this.port}${base}/sdk-relay?platform=harmonyos&stableDeviceId=${encodeURIComponent(stableId)}`;

    if (this.handshakeComplete && this.relayToken) {
      url += `&relayToken=${encodeURIComponent(this.relayToken)}`;
    } else if (this.pairCode) {
      url += `&pairCode=${encodeURIComponent(this.pairCode)}`;
    }

    return url;
  }

  private updateConnected(value: boolean, showToast: boolean = true): void {
    WindowSecureBypass.reportConnection(this.devicePluginOwnerId, value);
    if (this.connected === value) return;
    this.connected = value;
    if (showToast) {
      ConnectionToast.show(value, 'remote', this.host);
    }
    this.onConnectionChange?.(value);
  }

  private scheduleReconnect(): void {
    if (this.stopped || this.relayToken === null) return;
    if (this.reconnectTimer >= 0) return;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (!this.stopped) {
        this.connect();
      }
    }, RECONNECT_DELAY_MS);
  }
}
