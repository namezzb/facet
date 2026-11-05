import { socket } from '@kit.NetworkKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { Context } from '@kit.AbilityKit';
import { WebSocketFrameCodec, WebSocketFrame, OPCODE_TEXT, OPCODE_BINARY, OPCODE_CLOSE, OPCODE_PING } from './WebSocketFrame';
import { MessageCodec } from './MessageCodec';
import { RequestHandler } from './RequestHandler';
import { AsyncRequestHandler } from './AsyncRequestHandler';
import { FacetConfiguration } from '../Configuration';
import { Facet } from '../Facet';
import { EventStore, Params } from '../EventStore';
import { ServerLifecycleEvents } from './ServerLifecycleEvents';
import { ConnectionToast } from '../ConnectionToast';
import { JpegLiveViewSession } from '../liveview/JpegLiveViewSession';
import { LiveViewSession } from '../liveview/LiveViewSession';
import { WsRequest, StartLiveViewResult, StopLiveViewResult, OkResult } from './MessageTypes';
import { DeviceTouchEmitter } from '../DeviceTouchEmitter';
import { DevicePluginRequestHandler } from './DevicePluginRequestHandler';
import { DevicePluginRuntime } from '../DevicePluginRuntime';
import { WindowSecureBypass } from '../WindowSecureBypass';

interface SocketReceiveObject {
  message: ArrayBuffer;
  remoteInfo: socket.SocketRemoteInfo;
}

const TAG = 'FacetSDK';
const TOAST_DEBOUNCE_MS = 2000;
const SDK_READY_NOTIFY_PORT: number = 47299;
const SDK_READY_MAGIC: string = 'FACET_SDK_READY';
const SDK_READY_RETRY_DELAYS_MS: number[] = [200, 500];
/** 绑端口前探测「已有人在听」的连接超时：本机回环，连不上会立刻被拒，这里只兜底挂住的情况。 */
const PORT_PROBE_TIMEOUT_MS: number = 300;

interface ClientConnection {
  clientId: number;
  tcpSocket: socket.TCPSocketConnection;
  buffer: ArrayBuffer;
  handshakeComplete: boolean;
  /** 最后一次收到对端数据的时刻（epoch ms）。空闲回收与保活 ping 的判据，见 `reap`。 */
  lastActivityMs: number;
}

/**
 * 空闲多久开始 ping、多久判死。
 *
 * **为什么需要这套（2026-08-18 定位）**：对端断开时 `conn.on('close')` 到底会不会触发，
 * 在这台机器上一直没有直接证据（todo 里那条曾两次误判就是栽在「从 `Recv-Q` 推断」）。
 * 但可以确定的是：如果它不触发，我们就永远不会 `close()` 自己这一端，连接卡在 `CLOSE_WAIT`，
 * 攒够之后 `0.0.0.0:47310` 的 accept 队列塞满，**新连接再也进不来** —— 表现是「app 平面用
 * 一会儿就没了」，core 侧每 10s 一条 `setTouchVisualizer not delivered`，配置下不去、
 * 事件上不来。2026-08-18 一整天的验证都在被它上税。
 *
 * 所以不再依赖那个事件：**按活跃度主动收**。ping 之后对端（`ws`）会自动回 pong，
 * 于是「对端还在不在」从推断变成可观测。
 */
const PING_AFTER_IDLE_MS: number = 15_000;
const DEAD_AFTER_IDLE_MS: number = 45_000;
const REAP_INTERVAL_MS: number = 5_000;

export class WebSocketServer {
  private context: Context;
  private configuration: FacetConfiguration;
  private server: socket.TCPSocketServer | null = null;
  private clients: Map<number, ClientConnection> = new Map();
  private nextClientId: number = 1;
  private requestHandler: RequestHandler;
  private asyncHandler: AsyncRequestHandler;
  private boundPort: number = 0;
  private running: boolean = false;
  private connectToastTimer: number = -1;
  private disconnectToastTimer: number = -1;
  private connectToastShown: boolean = false;
  private jpegLiveViewSession: JpegLiveViewSession | null = null;
  private h264LiveViewSession: LiveViewSession | null = null;
  private reaperTimer: number = -1;
  private readyNotifyTimer: number = -1;
  /** 退后台时让出了端口，回前台要重新绑定（见 `suspendForBackground`）。 */
  private suspended: boolean = false;
  /** 正在异步 close 的监听 socket；重新 listen 前要等它真正放掉端口。 */
  private closing: Promise<void> | null = null;
  private resuming: Promise<void> | null = null;

  eventSink: ((eventName: string, data: Object) => void) | null = null;
  binarySink: ((data: ArrayBuffer) => void) | null = null;

  constructor(context: Context, configuration: FacetConfiguration) {
    this.context = context;
    this.configuration = configuration;
    this.requestHandler = new RequestHandler(context, configuration, DeviceTouchEmitter.LOCAL_CONTROL_DEMAND);
    this.asyncHandler = new AsyncRequestHandler(
      context,
      (eventName: string, data: Object) => { this.broadcastEvent(eventName, data); },
    );
  }

  async start(): Promise<void> {
    if (this.running) {
      ServerLifecycleEvents.startSkipped('alreadyRunning');
      return;
    }
    await this.listenAndServe();
    EventStore.shared().record('facet.sdk.started',
      Params.of('portStart', this.configuration.portStart).and('portEnd', this.configuration.portEnd).and('boundPort', this.boundPort));
  }

  private async listenAndServe(): Promise<void> {
    if (this.closing) await this.closing;
    const srv = socket.constructTCPSocketServerInstance();
    this.server = srv;

    let port = 0;
    try {
      port = await this.bindFirstAvailable(srv);
    } catch (e) {
      ServerLifecycleEvents.bindFailed(this.configuration.portStart, this.configuration.portEnd, e as Error);
      throw e as Error;
    }
    this.boundPort = port;
    this.running = true;

    console.info(`${TAG}: WebSocket server listening on ${port}`);
    ServerLifecycleEvents.listening(port);

    srv.on('connect', (connection: socket.TCPSocketConnection) => {
      this.handleNewConnection(connection);
    });

    // 空闲回收：不依赖 on('close')，见 PING_AFTER_IDLE_MS
    this.reaperTimer = setInterval(() => { this.reap(); }, REAP_INTERVAL_MS);

    // fire-and-forget：HDC rport 存在时主动唤醒 Gateway 扫描；普通用户设备上连接失败即静默退避，
    // 不阻塞 SDK cold start，也不依赖 App Plane 已经建立。
    this.notifyGatewayReady(port, 0);
  }

  stop(): void {
    this.running = false;
    this.suspended = false;
    this.closeClientsAndListener();
  }

  /**
   * App 退到后台：让出端口，回前台再绑（与 iOS `suspendForBackground`、Android 同语义）。
   *
   * 端口只有 47310–47319 十个，前台 App 才需要被采集。后台进程一直占着，同一台设备上多个集成了
   * SDK 的 App 就只能先到先得 —— gateway 连到的可能是一个早已退到后台的 App（用户 2026-09-15 指定的优化）。
   * 先推一条 `liveViewState: backgrounded` 让对端知道是退后台而不是断线，再断连接、关监听。
   *
   * `TCPSocketServer.close()` 是 API 20 起才有的：更低的系统上监听 socket 关不掉，只能停掉 LiveView，
   * 端口照旧占着 —— 记一条事件说明为什么没让出，不假装让出了。
   */
  suspendForBackground(): void {
    if (!this.running || this.suspended) return;
    if (!WebSocketServer.canCloseListener()) {
      this.stopLiveViewSession();
      ServerLifecycleEvents.suspended(this.boundPort, this.server !== null, false,
        `tcp-server-close-unavailable (API ${deviceInfo.sdkApiVersion})`);
      return;
    }
    const state: Record<string, Object> = { 'reason': 'backgrounded' };
    this.broadcastEvent('liveViewState', state);
    // closeClientsAndListener 会把 boundPort 清零，先记
    ServerLifecycleEvents.suspended(this.boundPort, this.server !== null, true);
    this.suspended = true;
    this.closeClientsAndListener();
  }

  resumeFromBackground(): void {
    if (!this.running) return;
    if (this.resuming) {
      ServerLifecycleEvents.resume('alreadyResuming');
      return;
    }
    if (!this.suspended) {
      ServerLifecycleEvents.resume('skipped', this.boundPort);
      return;
    }
    this.suspended = false;
    ServerLifecycleEvents.resume('starting');
    // 绑端口失败已在 listenAndServe 里记成 facet.server.bindFailed
    this.resuming = this.listenAndServe()
      .catch((e: Error) => {
        // 还原成「已让出」，下次回前台再试；否则会停在「在运行、却不监听」。
        this.suspended = true;
        console.error(`${TAG}: rebind after background failed: ${e.message}`);
      })
      .finally(() => { this.resuming = null; });
  }

  /** 监听 socket 能不能真正关掉（`TCPSocketServer.close()` @since 20）。 */
  private static canCloseListener(): boolean {
    return deviceInfo.sdkApiVersion >= 20;
  }

  private closeClientsAndListener(): void {
    this.requestHandler.clearDeviceTouchDemand();
    if (this.reaperTimer !== -1) {
      clearInterval(this.reaperTimer);
      this.reaperTimer = -1;
    }
    if (this.readyNotifyTimer !== -1) {
      clearTimeout(this.readyNotifyTimer);
      this.readyNotifyTimer = -1;
    }
    this.stopLiveViewSession();
    const stopKeys = this.clients.keys();
    let stopNext = stopKeys.next();
    while (!stopNext.done) {
      const client = this.clients.get(stopNext.value);
      if (client) {
        if (client.handshakeComplete) {
          WindowSecureBypass.reportConnection(this.screenCaptureBypassSource(client.clientId), false);
        }
        DevicePluginRuntime.releaseOwner(this.devicePluginOwner(client.clientId));
        try {
          client.tcpSocket.close();
        } catch (_) {
          // ignore
        }
      }
      stopNext = stopKeys.next();
    }
    this.clients.clear();
    if (this.server) {
      ServerLifecycleEvents.acceptLoopExited(this.boundPort, !this.running, WebSocketServer.canCloseListener(), this.suspended);
      // TCPSocketServer.close() 是 @since 20：有就真关、让出端口；低 API（对外分发目标）上只能解绑
      // connect 监听停止接收新连接 + 释放引用（客户端连接已在上面逐个 close），端口仍被占着。
      const srv = this.server;
      try { srv.off('connect'); } catch (_) {
        // ignore
      }
      if (WebSocketServer.canCloseListener()) {
        this.closing = srv.close()
          .catch((e: Error) => { console.warn(`${TAG}: listener close failed: ${e.message}`); })
          .finally(() => { this.closing = null; });
      }
      this.server = null;
    }
    this.boundPort = 0;
  }

  private stopLiveViewSession(): void {
    this.jpegLiveViewSession?.stop();
    this.jpegLiveViewSession = null;
    this.h264LiveViewSession?.stop();
    this.h264LiveViewSession = null;
  }

  getPort(): number {
    return this.boundPort;
  }

  isRunning(): boolean {
    return this.running;
  }

  private notifyGatewayReady(boundPort: number, attempt: number): void {
    void this.sendGatewayReady(boundPort)
      .then(() => {
        EventStore.shared().record('facet.sdk.readyNotified',
          Params.of('boundPort', boundPort).and('attempt', attempt));
      })
      .catch(() => {
        if (!this.running || attempt >= SDK_READY_RETRY_DELAYS_MS.length) return;
        this.readyNotifyTimer = setTimeout(() => {
          this.readyNotifyTimer = -1;
          this.notifyGatewayReady(boundPort, attempt + 1);
        }, SDK_READY_RETRY_DELAYS_MS[attempt]);
      });
  }

  private async sendGatewayReady(boundPort: number): Promise<void> {
    const client = socket.constructTCPSocketInstance();
    try {
      await client.bind({ address: '127.0.0.1', port: 0 });
      await client.connect({
        address: { address: '127.0.0.1', port: SDK_READY_NOTIFY_PORT },
        timeout: 300,
      });
      await client.send({ data: `${SDK_READY_MAGIC} ${boundPort}\n` });
    } finally {
      try { await client.close(); } catch (_) {}
    }
  }

  /**
   * 唯一的发送出口。**`TCPSocketConnection.send()` 返回 Promise**，所以失败是一个
   * **rejection 而不是 throw** —— 原先四处调用点都是「不 await、不 catch，外面套个
   * try/catch」，那个 catch 永远抓不到东西，而注释却写着「client disconnected,
   * will be cleaned up」。实际上没有任何人清理：连接就这么留在表里、fd 留在 CLOSE_WAIT，
   * 直到 accept 队列塞满、整条 app 平面消失（2026-08-18 定位，见 PING_AFTER_IDLE_MS）。
   *
   * 现在发送失败即判定对端已走，就地回收。
   */
  private sendFrame(client: ClientConnection, frame: ArrayBuffer): void {
    try {
      client.tcpSocket.send({ data: frame }).catch((e: Object) => {
        EventStore.shared().record('facet.ws.clientGone',
          Params.of('clientId', client.clientId).and('via', 'send-failed').and('error', `${e}`));
        this.handleDisconnect(client.clientId);
      });
    } catch (e) {
      // 同步就抛（参数非法等）：也按对端不可用处理，别把连接留在表里
      EventStore.shared().record('facet.ws.clientGone',
        Params.of('clientId', client.clientId).and('via', 'send-threw').and('error', `${e}`));
      this.handleDisconnect(client.clientId);
    }
  }

  /**
   * 按活跃度回收连接：空闲 15s 先 ping，45s 还没动静就判死。
   *
   * 这是那条 accept 卡死的根治手段 —— 不再等 `on('close')`。见 PING_AFTER_IDLE_MS。
   */
  private reap(): void {
    const now = Date.now();
    const keys = this.clients.keys();
    let next = keys.next();
    const dead: number[] = [];
    const stale: ClientConnection[] = [];
    while (!next.done) {
      const client = this.clients.get(next.value);
      if (client) {
        const idle = now - client.lastActivityMs;
        if (idle > DEAD_AFTER_IDLE_MS) dead.push(client.clientId);
        else if (idle > PING_AFTER_IDLE_MS && client.handshakeComplete) stale.push(client);
      }
      next = keys.next();
    }
    for (const clientId of dead) {
      EventStore.shared().record('facet.ws.clientGone',
        Params.of('clientId', clientId).and('via', 'idle-reaped').and('idleMs', DEAD_AFTER_IDLE_MS));
      this.handleDisconnect(clientId);
    }
    for (const client of stale) {
      this.sendFrame(client, WebSocketFrameCodec.encodePing(new ArrayBuffer(0)));
    }
  }

  broadcastEvent(eventName: string, data: Object): void {
    const message = MessageCodec.encodeEvent(eventName, data);
    const frame = WebSocketFrameCodec.encodeText(message);
    this.broadcastFrame(frame);
  }

  broadcastBinary(data: ArrayBuffer): void {
    const frame = WebSocketFrameCodec.encodeBinary(data);
    this.broadcastFrame(frame);
  }

  private broadcastFrame(frame: ArrayBuffer): void {
    const bcastKeys = this.clients.keys();
    let bcastNext = bcastKeys.next();
    while (!bcastNext.done) {
      const client = this.clients.get(bcastNext.value);
      if (client && client.handshakeComplete) {
        this.sendFrame(client, frame);
      }
      bcastNext = bcastKeys.next();
    }
  }

  /**
   * 逐个端口试绑。**先探测、再 listen**，不能只靠 listen 抛不抛：
   *
   * HarmonyOS 6.1.1 上 `TCPSocketServer.listen` 对**已被别的进程占住**的端口照样 resolve
   * （NETSTACK 日志 `listen success`，紧跟着 `currentFd: -1 is error`），于是第一轮就 return、
   * 端口范围形同虚设 —— 2026-10-03 ALN-AL00 实测：优酷鸿蒙版先占 47310，demo 再起时也报
   * 「listening on 47310 / SDK started」，而设备上 47310 只有优酷那一个监听 socket（inode 不变）；
   * gateway 连 47310 连到的是优酷，demo 的 app 面永远出不来（todo 2026-09-15 那条「静默失败」）。
   *
   * 所以先拿客户端连一下 127.0.0.1:port：连得上 = 已有人在听，跳过；连不上才 listen。
   */
  private async bindFirstAvailable(srv: socket.TCPSocketServer): Promise<number> {
    let lastError: Error | null = null;
    for (let port = this.configuration.portStart; port <= this.configuration.portEnd; port++) {
      if (await this.portHasListener(port)) {
        lastError = new Error(`port ${port} is already served by another process`);
        console.info(`${TAG}: port ${port} already has a listener, trying the next one`);
        continue;
      }
      try {
        await srv.listen({ address: '0.0.0.0', port: port, family: 1 });
        return port;
      } catch (e) {
        lastError = e as Error;
      }
    }
    throw lastError ?? new Error('no Facet SDK port available');
  }

  /** 本机这个端口上是不是已经有人在 listen（连得上即是）。探测失败一律当「没有」，交给 listen 自己判。 */
  private async portHasListener(port: number): Promise<boolean> {
    const probe = socket.constructTCPSocketInstance();
    try {
      await probe.bind({ address: '127.0.0.1', port: 0 });
      await probe.connect({ address: { address: '127.0.0.1', port: port }, timeout: PORT_PROBE_TIMEOUT_MS });
      return true;
    } catch (_) {
      return false;
    } finally {
      try { await probe.close(); } catch (_) {}
    }
  }

  private handleNewConnection(conn: socket.TCPSocketConnection): void {
    const clientId = this.nextClientId++;
    const client: ClientConnection = {
      clientId: clientId,
      tcpSocket: conn,
      buffer: new ArrayBuffer(0),
      handshakeComplete: false,
      lastActivityMs: Date.now(),
    };
    this.clients.set(clientId, client);

    conn.on('message', (value: SocketReceiveObject) => {
      this.handleData(client, value.message);
    });

    // 留痕是刻意的：`on('close')` 在这台机器上到底触发不触发，此前只有「从 Recv-Q 推断」，
    // 而那种推断已经错过两次（见 planning/todo.md 那条的警告）。记下来，下次直接读数。
    conn.on('close', () => {
      EventStore.shared().record('facet.ws.clientGone',
        Params.of('clientId', clientId).and('via', 'close-event'));
      this.handleDisconnect(clientId);
    });

    conn.on('error', () => {
      EventStore.shared().record('facet.ws.clientGone',
        Params.of('clientId', clientId).and('via', 'error-event'));
      this.handleDisconnect(clientId);
    });
  }

  private handleData(client: ClientConnection, data: ArrayBuffer): void {
    client.lastActivityMs = Date.now();
    client.buffer = WebSocketServer.concatBuffers(client.buffer, data);

    if (!client.handshakeComplete) {
      this.tryHandshake(client);
      return;
    }

    this.processFrames(client);
  }

  private tryHandshake(client: ClientConnection): void {
    const decoder = new util.TextDecoder();
    const text = decoder.decodeToString(new Uint8Array(client.buffer));
    const endOfHeaders = text.indexOf('\r\n\r\n');
    if (endOfHeaders < 0) return;

    const headers = text.substring(0, endOfHeaders);
    const keyMatch = headers.match(/Sec-WebSocket-Key:\s*(.+)/i);
    if (!keyMatch) {
      client.tcpSocket.close();
      this.clients.delete(client.clientId);
      return;
    }

    const acceptKey = this.computeAcceptKey(keyMatch[1].trim());
    const response = [
      'HTTP/1.1 101 Switching Protocols',
      'Upgrade: websocket',
      'Connection: Upgrade',
      `Sec-WebSocket-Accept: ${acceptKey}`,
      '',
      '',
    ].join('\r\n');

    const encoder = new util.TextEncoder();
    const responseBytes = encoder.encodeInto(response);
    this.sendFrame(client, responseBytes.buffer as ArrayBuffer);

    const remaining = endOfHeaders + 4;
    const encoder2 = new util.TextEncoder();
    const headerBytes = encoder2.encodeInto(text.substring(0, remaining));
    client.buffer = client.buffer.slice(headerBytes.byteLength);
    client.handshakeComplete = true;

    WindowSecureBypass.reportConnection(this.screenCaptureBypassSource(client.clientId), true);
    this.onClientConnected();
    this.processFrames(client);
  }

  private processFrames(client: ClientConnection): void {
    let offset = 0;
    while (offset < client.buffer.byteLength) {
      const result = WebSocketFrameCodec.readFrame(client.buffer, offset);
      if (!result) break;

      offset += result.bytesConsumed;
      const frame = result.frame;

      if (frame.opcode === OPCODE_CLOSE) {
        client.tcpSocket.close();
        this.handleDisconnect(client.clientId);
        return;
      }

      if (frame.opcode === OPCODE_PING) {
        const pong = WebSocketFrameCodec.encodePong(frame.payload);
        this.sendFrame(client, pong);
        continue;
      }

      if (frame.opcode === OPCODE_TEXT) {
        this.handleTextFrame(client, frame);
      }
    }

    if (offset > 0) {
      client.buffer = client.buffer.slice(offset);
    }
  }

  private handleTextFrame(client: ClientConnection, frame: WebSocketFrame): void {
    const text = WebSocketFrameCodec.frameText(frame);
    const request = MessageCodec.decodeRequest(text);
    if (!request) {
      const errorResponse = MessageCodec.encodeError(0, 'E_BAD_MESSAGE', 'invalid request');
      this.sendText(client, errorResponse);
      return;
    }

    if (DevicePluginRequestHandler.supports(request.method)) {
      DevicePluginRequestHandler.handle(request, text, this.devicePluginOwner(client.clientId)).then((response: string) => {
        this.sendText(client, response);
      }).catch((e: Error) => {
        this.sendText(client, MessageCodec.encodeError(
          request.tag,
          'E_DEVICE_PLUGIN_HANDLER',
          e.message ?? String(e),
        ));
      });
      return;
    }

    // LiveView methods handled inline
    if (request.method === 'startLiveView' || request.method === 'stopLiveView' ||
      request.method === 'updateLiveView' || request.method === 'requestKeyframe') {
      this.handleLiveViewMethod(client, request, text);
      return;
    }

    // hitTestAndHighlightAtPoint handled inline (needs UI context)
    if (request.method === 'hitTestAndHighlightAtPoint') {
      const params = MessageCodec.requestParams(text);
      const result = this.requestHandler.handleHitTestAndHighlight(params);
      this.sendText(client, MessageCodec.encodeResponse(request.tag, result));
      return;
    }

    // Async screenshot methods
    if (request.method === 'getScreenshot') {
      const send = (msg: string): void => { this.sendText(client, msg); };
      this.asyncHandler.handleScreenshot(send, request, text);
      return;
    }

    if (request.method === 'getViewScreenshots') {
      const send = (msg: string): void => { this.sendText(client, msg); };
      this.asyncHandler.handleViewScreenshots(send, request, text);
      return;
    }

    // Async input command (accessibility gesture injection)
    if (request.method === 'inputCommand') {
      const send = (msg: string): void => { this.sendText(client, msg); };
      this.asyncHandler.handleInputCommand(send, request, text);
      return;
    }

    // Async orientation change (await result so the gateway sees the real error)
    if (request.method === 'setOrientation') {
      this.handleSetOrientation(client, request, MessageCodec.requestParams(text));
      return;
    }

    // 兜底：dispatch 内部有 try-catch，但 encodeError 自身抛出、或将来新增 reject 路径时，
    // 客户端会永远收不到响应（还会留下一个 unhandled rejection）。宁可回一个错，也不要静默吊死。
    this.requestHandler.dispatch(request, text)
      .then((response: string) => { this.sendText(client, response); })
      .catch((error: Error) => {
        console.error('[FacetSDK] dispatch failed: ' + error.message);
        try { this.sendText(client, MessageCodec.encodeError(request.tag, 'E_INTERNAL', error.message)); } catch (_) { }
      });
  }

  private handleSetOrientation(client: ClientConnection, request: WsRequest, params: Record<string, Object>): void {
    const orientation = (params['orientation'] as string) ?? '';
    let target: window.Orientation;
    if (orientation === 'portrait') {
      target = window.Orientation.PORTRAIT;
    } else if (orientation === 'landscape') {
      target = window.Orientation.LANDSCAPE;
    } else if (orientation === 'auto' || orientation === 'unspecified') {
      target = window.Orientation.UNSPECIFIED;
    } else {
      this.sendText(client, MessageCodec.encodeError(request.tag, 'E_BAD_REQUEST', `unsupported orientation: ${orientation}`));
      return;
    }

    // 与 demo 强制横屏按钮同款路径（getLastWindow）：实测对 windowStage 缓存的
    // mainWindow 调 setPreferredOrientation 会 resolve 但不转屏。
    window.getLastWindow(this.context).then((win: window.Window) => {
      this.applyPreferredOrientation(client, request, win, target, orientation);
    }).catch(() => {
      const win = Facet.getMainWindow();
      if (!win) {
        this.sendText(client, MessageCodec.encodeError(request.tag, 'E_NO_WINDOW', 'main window unavailable'));
        return;
      }
      this.applyPreferredOrientation(client, request, win, target, orientation);
    });
  }

  private applyPreferredOrientation(
    client: ClientConnection,
    request: WsRequest,
    win: window.Window,
    target: window.Orientation,
    orientation: string,
  ): void {
    win.setPreferredOrientation(target).then(() => {
      const result: OkResult = { ok: true };
      this.sendText(client, MessageCodec.encodeResponse(request.tag, result));
      EventStore.shared().record('facet.orientation.set', Params.of('orientation', orientation));
    }).catch((e: Error) => {
      this.sendText(client, MessageCodec.encodeError(request.tag, 'E_ORIENTATION_FAILED', e.message ?? String(e)));
    });
  }

  private handleLiveViewMethod(client: ClientConnection, request: WsRequest, rawText: string): void {
    const params = MessageCodec.requestParams(rawText);

    switch (request.method) {
      case 'startLiveView': {
        this.stopLiveViewSession();

        const codec = (params['codec'] as string) ?? 'jpeg';
        const fps = (params['fps'] as number) ?? (codec === 'h264' ? 30 : 3);
        const quality = (params['quality'] as number) ?? 75;
        const maxSize = (params['maxSize'] as number) ?? 0;
        const bitrate = (params['bitrate'] as number) ?? 4000000;
        const keyframeInterval = (params['keyframeInterval'] as number) ?? 30;
        const sessionId = `harmony-${Date.now()}`;

        if (codec === 'h264') {
          // Try H.264 first
          const h264Session = new LiveViewSession(
            this.context, fps, bitrate, maxSize, keyframeInterval,
            (data: ArrayBuffer) => { this.broadcastBinary(data); },
            (state: Object) => { this.broadcastEvent('liveViewState', state); },
          );
          h264Session.start(sessionId).then((started: boolean) => {
            if (started) {
              this.h264LiveViewSession = h264Session;
              const h264Result: StartLiveViewResult = {
                ok: true,
                sessionId: sessionId,
                streamBackend: 'window-snapshot',
                codec: 'h264',
                capabilities: ['hotMaxSize', 'hotBitrate'],
              };
              this.sendText(client, MessageCodec.encodeResponse(request.tag, h264Result as Object));
            } else {
              // Fallback to JPEG
              this.startJpegSession(client, request.tag, sessionId,
                Math.min(fps, 10), quality, maxSize);
            }
          });
        } else {
          this.startJpegSession(client, request.tag, sessionId, fps, quality, maxSize);
        }
        break;
      }
      case 'stopLiveView': {
        const jpegSent = this.jpegLiveViewSession?.stop() ?? 0;
        const h264Sent = this.h264LiveViewSession?.stop() ?? 0;
        this.jpegLiveViewSession = null;
        this.h264LiveViewSession = null;
        EventStore.shared().record('facet.liveView.stopped');
        const stopResult: StopLiveViewResult = { ok: true, framesSent: jpegSent + h264Sent };
        this.sendText(client, MessageCodec.encodeResponse(request.tag, stopResult as Object));
        break;
      }
      case 'updateLiveView': {
        const ok = this.h264LiveViewSession?.update(
          params['fps'] as number | undefined,
          params['maxSize'] as number | undefined,
          params['bitrate'] as number | undefined,
        ) ?? false;
        if (!ok && this.jpegLiveViewSession) {
          this.jpegLiveViewSession.updateConfig(
            params['fps'] as number | undefined,
            params['quality'] as number | undefined,
            params['maxSize'] as number | undefined,
          );
        }
        const updateResult: OkResult = { ok: true };
        this.sendText(client, MessageCodec.encodeResponse(request.tag, updateResult as Object));
        break;
      }
      case 'requestKeyframe': {
        this.h264LiveViewSession?.requestKeyframe();
        const kfResult: OkResult = { ok: true };
        this.sendText(client, MessageCodec.encodeResponse(request.tag, kfResult as Object));
        break;
      }
    }
  }

  private startJpegSession(client: ClientConnection, tag: number,
    sessionId: string, fps: number, quality: number, maxSize: number): void {
    const session = new JpegLiveViewSession(
      this.context, fps, quality, maxSize, sessionId,
      (eventName: string, data: Object) => {
        this.broadcastEvent(eventName, data);
      },
    );
    this.jpegLiveViewSession = session;
    session.start();

    EventStore.shared().record('facet.liveView.started',
      Params.of('sessionId', sessionId).and('streamBackend', 'window-snapshot').and('codec', 'jpeg'));

    const jpegResult: StartLiveViewResult = {
      ok: true,
      sessionId: sessionId,
      streamBackend: 'window-snapshot',
      codec: 'jpeg',
      capabilities: ['hotMaxSize'],
    };
    this.sendText(client, MessageCodec.encodeResponse(tag, jpegResult as Object));
  }

  private sendText(client: ClientConnection, message: string): void {
    this.sendFrame(client, WebSocketFrameCodec.encodeText(message));
  }

  private handleDisconnect(clientId: number): void {
    DevicePluginRuntime.releaseOwner(this.devicePluginOwner(clientId));
    // 先从 map 删除，避免下面 close() 若同步再触发 'close' 事件导致重入 double-close。
    const client = this.clients.get(clientId);
    this.clients.delete(clientId);
    if (client?.handshakeComplete) {
      WindowSecureBypass.reportConnection(this.screenCaptureBypassSource(clientId), false);
    }
    // 关键：对端断开时必须关闭服务端 socket，否则 FD 卡在 CLOSE_WAIT 泄漏。
    // 网关每 ~2s probe 一次（连接+握手+断开），不关会累积到把 TCPSocketServer 打满、
    // 之后不再 accept 新连接（accept 队列塞满）→ 应用面探测握手无响应、挂不上。
    if (client) {
      try { client.tcpSocket.close(); } catch (_) {
        // 已关闭/异常忽略
      }
    }
    if (this.clients.size === 0) {
      this.requestHandler.clearDeviceTouchDemand();
      this.scheduleDisconnectToast();
    }
  }

  private devicePluginOwner(clientId: number): string {
    return `local:${clientId}`;
  }

  private screenCaptureBypassSource(clientId: number): string {
    return `local-websocket:${clientId}`;
  }

  private onClientConnected(): void {
    if (this.disconnectToastTimer >= 0) {
      clearTimeout(this.disconnectToastTimer);
      this.disconnectToastTimer = -1;
    }
    if (this.connectToastShown) return;
    if (this.connectToastTimer < 0) {
      this.connectToastTimer = setTimeout(() => {
        this.connectToastTimer = -1;
        if (this.clients.size > 0) {
          this.connectToastShown = true;
          ConnectionToast.show(true, 'local');
        }
      }, TOAST_DEBOUNCE_MS);
    }
  }

  private scheduleDisconnectToast(): void {
    if (this.connectToastTimer >= 0) {
      clearTimeout(this.connectToastTimer);
      this.connectToastTimer = -1;
    }
    if (this.disconnectToastTimer < 0) {
      this.disconnectToastTimer = setTimeout(() => {
        this.disconnectToastTimer = -1;
        if (this.clients.size === 0) {
          this.connectToastShown = false;
          ConnectionToast.show(false, 'local');
        }
      }, TOAST_DEBOUNCE_MS);
    }
  }

  private computeAcceptKey(key: string): string {
    const magic = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
    const combined = key + magic;
    const encoder = new util.TextEncoder();
    const data = encoder.encodeInto(combined);

    // SHA-1 hash
    const hash = WebSocketServer.sha1(data);
    return WebSocketServer.arrayBufferToBase64(hash.buffer as ArrayBuffer);
  }

  private static sha1(data: Uint8Array): Uint8Array {
    // SHA-1 implementation for WebSocket handshake
    const H = new Uint32Array([0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]);

    const msgLen = data.length;
    const bitLen = msgLen * 8;

    // Padding: message + 0x80 + zeros + 8-byte length
    const padLen = ((msgLen + 9) % 64 === 0) ? 0 : (64 - (msgLen + 9) % 64);
    const totalLen = msgLen + 1 + padLen + 8;
    const padded = new Uint8Array(totalLen);
    padded.set(data);
    padded[msgLen] = 0x80;
    // Length in bits as big-endian 64-bit
    const lenView = new DataView(padded.buffer, totalLen - 8, 8);
    lenView.setUint32(0, 0); // upper 32 bits
    lenView.setUint32(4, bitLen);

    const w = new Uint32Array(80);

    for (let block = 0; block < totalLen; block += 64) {
      const blockView = new DataView(padded.buffer, block, 64);
      for (let i = 0; i < 16; i++) {
        w[i] = blockView.getUint32(i * 4);
      }
      for (let i = 16; i < 80; i++) {
        const val = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
        w[i] = (val << 1) | (val >>> 31);
      }

      let a = H[0], b = H[1], c = H[2], d = H[3], e = H[4];

      for (let i = 0; i < 80; i++) {
        let f: number, k: number;
        if (i < 20) {
          f = (b & c) | ((~b) & d);
          k = 0x5A827999;
        } else if (i < 40) {
          f = b ^ c ^ d;
          k = 0x6ED9EBA1;
        } else if (i < 60) {
          f = (b & c) | (b & d) | (c & d);
          k = 0x8F1BBCDC;
        } else {
          f = b ^ c ^ d;
          k = 0xCA62C1D6;
        }
        const temp = (((a << 5) | (a >>> 27)) + f + e + k + w[i]) >>> 0;
        e = d;
        d = c;
        c = ((b << 30) | (b >>> 2)) >>> 0;
        b = a;
        a = temp;
      }

      H[0] = (H[0] + a) >>> 0;
      H[1] = (H[1] + b) >>> 0;
      H[2] = (H[2] + c) >>> 0;
      H[3] = (H[3] + d) >>> 0;
      H[4] = (H[4] + e) >>> 0;
    }

    const result = new Uint8Array(20);
    const resultView = new DataView(result.buffer);
    for (let i = 0; i < 5; i++) {
      resultView.setUint32(i * 4, H[i]);
    }
    return result;
  }

  private static arrayBufferToBase64(buffer: ArrayBuffer): string {
    const bytes = new Uint8Array(buffer);
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let result = '';

    for (let i = 0; i < bytes.length; i += 3) {
      const b0 = bytes[i];
      const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
      const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;

      result += chars.charAt(b0 >> 2);
      result += chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
      result += (i + 1 < bytes.length) ? chars.charAt(((b1 & 0xf) << 2) | (b2 >> 6)) : '=';
      result += (i + 2 < bytes.length) ? chars.charAt(b2 & 0x3f) : '=';
    }

    return result;
  }

  private static concatBuffers(a: ArrayBuffer, b: ArrayBuffer): ArrayBuffer {
    const result = new ArrayBuffer(a.byteLength + b.byteLength);
    const view = new Uint8Array(result);
    view.set(new Uint8Array(a), 0);
    view.set(new Uint8Array(b), a.byteLength);
    return result;
  }
}
