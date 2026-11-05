import { Context } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { ArkWebCollector } from './hierarchy/ArkWebCollector';
import { FacetConfiguration } from './Configuration';
import { WebSocketServer } from './transport/WebSocketServer';
import { RemoteConnectionManager } from './transport/RemoteConnectionManager';
import { StableDeviceId } from './StableDeviceId';
import { EventStore, Params } from './EventStore';
import { PopupShieldStore } from './PopupShieldStore';
import { ViewDataProviderRegistry, FacetViewDataProvider } from './ViewDataProvider';
import { ConnectionToast } from './ConnectionToast';
import { TouchVisualizerOverlay } from './highlight/TouchVisualizerOverlay';
import { HighlightOverlay } from './highlight/HighlightOverlay';
import { DeviceTouchEmitter } from './DeviceTouchEmitter';
import { ViewTreeChangeEmitter } from './ViewTreeChangeEmitter';
import { DevicePluginRuntime } from './DevicePluginRuntime';
import { WindowSecureBypass } from './WindowSecureBypass';
import { FacetBuiltinPlugin, normalizeBuiltinPlugins } from './plugins/BuiltinPlugin';

interface AppStateCallback {
  onApplicationForeground: () => void;
  onApplicationBackground: () => void;
}

export class Facet {
  private static server: WebSocketServer | null = null;
  private static currentContext: Context | null = null;
  private static currentConfig: FacetConfiguration | null = null;
  private static installedBuiltinPlugins: FacetBuiltinPlugin[] | null = null;
  private static mainWindow: window.Window | null = null;
  private static windowStage: window.WindowStage | null = null;
  private static lifecycleInstalled: boolean = false;
  private static currentAppState: string = 'foreground';

  static setWindowStage(windowStage: window.WindowStage): void {
    Facet.windowStage = windowStage;
    WindowSecureBypass.configure(() => Facet.mainWindow);
    windowStage.getMainWindow().then((win: window.Window) => {
      Facet.mainWindow = win;
      if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) DeviceTouchEmitter.bindWindow(win);
      if (Facet.pluginEnabled(FacetBuiltinPlugin.EVENTS)) ViewTreeChangeEmitter.bindWindow(win);
      if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) WindowSecureBypass.windowChanged();
    });
    // 连接浮层的两件事在这儿注入：去哪儿弹、点「断开连接」做什么。
    // 方向只能是 Facet → ConnectionToast —— 反过来 import 会成环，
    // 而那个环在真机上会把冷启动打崩（见 ConnectionToast 里的注释与 planning/242 §5.6）。
    ConnectionToast.configure(
      () => {
        const win = Facet.mainWindow;
        return win ? win.getUIContext() : null;
      },
      () => { Facet.disconnectRemote(); },
    );
    // 触点浮层同理：注入「去哪儿画」，而不是让 highlight 层反向 import Facet。
    // 给的是 window 而不是 UIContext —— 浮层还要从它身上量状态栏 avoid area 来对齐坐标。
    TouchVisualizerOverlay.configure(() => Facet.mainWindow);
    // 节点高亮层同一条通道（都是 OverlayManager，都要量 avoid area）。
    HighlightOverlay.configure(() => Facet.mainWindow);
    // 人手触摸上报（planning/258）：注入「挂到哪个窗口」+「事件往哪儿推」。
    // 推送口必须由这里注入 —— emitter 反向 import Facet 会成环。
    DeviceTouchEmitter.configure(
      () => Facet.mainWindow,
      (eventName: string, data: Object) => { Facet.emitSdkEvent(eventName, data); },
    );
  }

  static getWindowStage(): window.WindowStage | null { return Facet.windowStage; }
  static registerWebView(inspectorId: string, controller: webview.WebviewController): () => void {
    return ArkWebCollector.register(inspectorId, controller);
  }

  /**
   * 把一条 SDK 事件推给宿主机，**两条腿无条件都发**。
   *
   * 鸿蒙 SDK 同时可能挂在两种连接上：
   * - `WebSocketServer` —— **入向**，gateway 经 `hdc fport` 连进来（USB 场景）；
   * - `WebSocketClient` —— **出向**，SDK 主动连 core 的 `/sdk-relay`（远程配对场景）。
   *
   * 无条件双发是安全的：两者在没有对端时都自行早退（server 的 clients 表为空、
   * client 未 connected 直接 return）。反过来「判断当前是哪种模式再发一条」需要一个
   * 谁都不拥有的全局模式状态，而两种连接**可以同时存在**（USB 插着又配过远程），
   * 那时按模式二选一就会漏掉一条腿。
   *
   * ⚠️ 别照搬 Android 的经验：那边的 SDK 是**出向**中继，`broadcastEvent` 的含义与
   * 这里方向相反，两端的教训不能互抄。
   */
  static emitSdkEvent(eventName: string, data: Object): void {
    Facet.server?.broadcastEvent(eventName, data);
    RemoteConnectionManager.broadcastEventIfConnected(eventName, data);
  }

  static getMainWindow(): window.Window | null {
    return Facet.mainWindow;
  }

  static getContext(): Context | null {
    return Facet.currentContext;
  }

  static getAppState(): string {
    return Facet.currentAppState;
  }

  static getApplicationStateCode(): number {
    return Facet.currentAppState === 'background' ? 2 : 0;
  }

  /** Latest business-side device identifier supplied by the integrating App. */
  static getApplicationDeviceId(): string | null {
    return Facet.currentConfig?.applicationDeviceId ?? null;
  }

  static async start(context: Context, configuration: FacetConfiguration = new FacetConfiguration()): Promise<void> {
    const selected = normalizeBuiltinPlugins(configuration.builtInPlugins);
    if (Facet.installedBuiltinPlugins !== null && Facet.installedBuiltinPlugins.join(',') !== selected.join(',')) {
      throw new Error('Changing native plugins requires an App restart');
    }
    Facet.installedBuiltinPlugins = selected;
    const effective = new FacetConfiguration(configuration.portStart, configuration.portEnd,
      configuration.sdkVersion, configuration.applicationDeviceId, selected);
    await StableDeviceId.get(context);
    if (selected.indexOf(FacetBuiltinPlugin.DEBUG) >= 0) await PopupShieldStore.init(context);

    if (Facet.server) {
      Facet.server.stop();
    }

    Facet.currentContext = context;
    Facet.currentConfig = effective;
    ArkWebCollector.setEnabled(Facet.pluginEnabled(FacetBuiltinPlugin.WEBVIEW));
    if (Facet.pluginEnabled(FacetBuiltinPlugin.EXTENSIONS)) {
      DevicePluginRuntime.configureEventSender(
        (eventName: string, data: Object) => { Facet.emitSdkEvent(eventName, data); },
      );
    }
    if (Facet.pluginEnabled(FacetBuiltinPlugin.EVENTS)) {
      ViewTreeChangeEmitter.configure(
        (eventName: string, data: Object) => { Facet.emitSdkEvent(eventName, data); },
      );
      if (Facet.mainWindow) ViewTreeChangeEmitter.bindWindow(Facet.mainWindow);
    }
    if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG) && Facet.mainWindow) DeviceTouchEmitter.bindWindow(Facet.mainWindow);
    const server = new WebSocketServer(context, effective);
    Facet.server = server;
    await server.start();

    EventStore.shared().record('facet.sdk.started',
      Params.of('portStart', configuration.portStart).and('portEnd', configuration.portEnd).and('sdkVersion', configuration.sdkVersion));

    Facet.installLifecycleObservers(context);
    EventStore.shared().record('facet.lifecycle',
      Params.of('phase', Facet.currentAppState).and('source', 'sdk.start'));

    // Also try to reconnect remote if a persisted config exists
    const remote = RemoteConnectionManager.getInstance(context);
    remote.configureBuiltinPlugins(selected);
    remote.setFallbackToLocal(() => {
      // If remote fails, local is already running — nothing to do
    });
    remote.checkAndReconnect();

    // WS server 仍然冷启；人手触摸只在 Core/Gateway 下发真实消费 demand 后，绑定宿主
    // 已有根 FrameNode 的事件回调。它不创建 Overlay，不改变 NavDestination 生命周期。
  }

  private static pluginEnabled(id: FacetBuiltinPlugin): boolean {
    return Facet.currentConfig !== null && Facet.installedBuiltinPlugins !== null && Facet.installedBuiltinPlugins.indexOf(id) >= 0;
  }

  static stop(): void {
    DeviceTouchEmitter.dispose();
    ViewTreeChangeEmitter.dispose();
    if (Facet.server) {
      Facet.server.stop();
      Facet.server = null;
    }
    EventStore.shared().record('facet.sdk.stopped');
  }

  static isRunning(): boolean {
    return Facet.server?.isRunning() ?? false;
  }

  static getPort(): number {
    return Facet.server?.getPort() ?? 0;
  }

  static mark(tag: string, params: Params | null = null): void {
    EventStore.shared().record(tag, params);
  }

  static setLoginState(loggedIn: boolean, userId: string = ''): void {
    let p = Params.of('loggedIn', loggedIn);
    if (userId.length > 0) {
      p = p.and('userId', userId);
    }
    EventStore.shared().record('facet.app.loginState', p);
  }

  static registerViewDataProvider(provider: FacetViewDataProvider): void {
    ViewDataProviderRegistry.register(provider);
  }

  private static installLifecycleObservers(context: Context): void {
    if (Facet.lifecycleInstalled) {
      return;
    }
    Facet.lifecycleInstalled = true;

    try {
      const appContext = context.getApplicationContext();
      const callback: AppStateCallback = {
        onApplicationForeground(): void {
          Facet.currentAppState = 'foreground';
          Facet.server?.resumeFromBackground();
          if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) DeviceTouchEmitter.setApplicationActive(true);
          if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) WindowSecureBypass.setApplicationActive(true);
          EventStore.shared().record('facet.lifecycle',
            Params.of('phase', 'foreground').and('source', 'onApplicationForeground'));
        },
        onApplicationBackground(): void {
          Facet.currentAppState = 'background';
          // 后台不占端口：多个集成了 SDK 的 App 才能在同一台设备上共存（见 WebSocketServer.suspendForBackground）。
          Facet.server?.suspendForBackground();
          if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) DeviceTouchEmitter.setApplicationActive(false);
          if (Facet.pluginEnabled(FacetBuiltinPlugin.DEBUG)) WindowSecureBypass.setApplicationActive(false);
          EventStore.shared().record('facet.lifecycle',
            Params.of('phase', 'background').and('source', 'onApplicationBackground'));
        },
      };
      appContext.on('applicationStateChange', callback);
    } catch (e) {
      console.error('[FacetSDK] installLifecycleObservers failed: ' + ((e as Error).message));
    }
  }

  // --- Remote mode ---

  static async connectRemote(context: Context, host: string, port: number = 49170,
    pairCode: string, ttl: number = 3600): Promise<void> {
    const effectiveContext = Facet.currentContext ?? context;
    const remote = RemoteConnectionManager.getInstance(effectiveContext);
    remote.setFallbackToLocal(() => {
      if (!Facet.isRunning() && Facet.currentContext && Facet.currentConfig) {
        Facet.start(Facet.currentContext, Facet.currentConfig);
      }
    });
    await remote.connect(host, port, pairCode, ttl);
  }

  static async disconnectRemote(): Promise<void> {
    if (!Facet.currentContext) return;
    const remote = RemoteConnectionManager.getInstance(Facet.currentContext);
    await remote.disconnect();
  }

  static async handleRemoteURL(url: string): Promise<void> {
    if (!Facet.currentContext) return;
    const remote = RemoteConnectionManager.getInstance(Facet.currentContext);
    await remote.handleUri(url);
  }
}
