import { FrameNode, UIContext, window } from '@kit.ArkUI';
import { EventStore, Params } from './EventStore';
import { drawTouchVisualizer } from './transport/TouchVisualizerDraw';

/** 页面内容尚未 attach 时的有限重试；只在存在真实消费 demand 时运行。 */
const ATTACH_RETRY_MS: number = 100;
const ATTACH_RETRY_MAX: number = 50;

/**
 * 采样最小位移（vp）。与 iOS（`minMoveDelta = 2` pt）/ Android 同值。
 *
 * 手指静止时 `.onTouch()` 照样按触摸采样率来（实测这台机 52~118Hz），逐条上报只会把
 * WS 塞满，而且没有任何信息量。`began` / `ended` 无条件发，否则短按会整笔消失。
 */
const MIN_MOVE_DELTA_VP: number = 2;

/**
 * **设备端画一个拖尾点的最小间隔（ms）。只节流绘制，不节流上报。**
 *
 * 取 60ms ≈ 16 点/秒；配上 `TRAIL_TTL_MS = 700`，屏幕上常驻约 11 个点，视觉上是连续拖尾。
 * 一次 1.5s 慢拖有 ~79 条 `moved`，逐条落点就是 79 次 `spawn` + 79 个 TTL 定时器，
 * 而 `MAX_DOTS` 是 24 —— 四分之三的节点建出来就被 `enforceLimit` 立刻摘掉，纯浪费。
 *
 * 节流只为避免无用的绘制节点；触摸事件上报仍保持完整流。
 */
const DEVICE_DOT_MIN_GAP_MS: number = 60;

/**
 * 人手直接摸设备屏幕 → `deviceTouch` 流（planning/32 `sources.device` · 258）。
 *
 * 方向与 `inputCommand` 相反：那条是「让设备动」，这条是「设备被人碰了」。在此之前
 * 鸿蒙**一条都不报**，于是远端看 LiveView 的人完全看不见真机旁边的人在干什么 ——
 * iOS / Android 早就有这条腿，鸿蒙是三端唯一的缺口。
 *
 * ## 为什么绑定宿主已有根节点
 *
 * iOS / Android 各有一条不需要宿主配合的全局入口（`UIWindow.sendEvent` 交换、
 * `dispatchTouchEvent`），鸿蒙**没有对应物**。三个候选里：
 *
 * - `UIObserver.willClick` / `beforePanStart`：拿不到连续的 `moved`，而
 *   `DeviceTouchEvent` 的契约把「必须流式」写成硬要求 —— 只在抬手时报一次，
 *   远端观众整个拖动过程什么都看不到。
 * - `@ohos.multimodalInput.inputMonitor`：要 `INPUT_MONITORING`（system 级），
 *   普通应用签不到。与 `SYSTEM_FLOAT_WINDOW`、无障碍扩展是同一堵墙，按 257a 的口径不做。
 * - 早期用全屏 Transparent Overlay 拿到了完整流且不阻塞下层交互，但它会改变复杂
 *   Navigation 宿主的退后台生命周期顺序（优酷实证，planning/258 §5.10）。
 * - 最终方案通过 `FrameNode.commonEvent.setOnTouch()` 把回调绑定到宿主已经存在的页面根节点。
 *   不 add/show/hide/remove 任何监听 Overlay，因此通道建立与窗口退后台都不再改 UI 树。
 *   2026-08-31 Demo 真机验证：同一笔手势同时收到完整 down/move/up 和 Scroll drag start/end。
 *
 * ## 跟随独立消费 demand 挂载
 *
 * server 仍在 `Facet.start()` 冷启；Core/Gateway 汇总 LiveView、录制等真实消费者，
 * 再通过 App-plane 配置本层。视频可以由 SDK、HDC 或 hoscrcpy 承载，监听需求不跟视频选路绑定。
 * 不能跟着 243 的 `deviceOverlay` 开关：它表达「要不要**画在设备上**」，这里表达
 * 「有没有观察者需要**上报**」，两件事由独立 demand 控制。
 *
 * 根节点只在 demand 首次到来后自动发现并绑定；SDK server 仍随 App 冷启。
 */
export class DeviceTouchEmitter {
  /** 推给宿主机的 SDK 事件名（server / gateway 两侧同名）。 */
  static readonly EVENT_NAME: string = 'deviceTouch';
  static readonly LOCAL_CONTROL_DEMAND: string = 'local-control';
  static readonly REMOTE_CONTROL_DEMAND: string = 'remote-control';

  /**
   * 本地 USB 与远程 relay 可以同时观察同一个 App。用来源集合折叠需求，避免一条腿停止
   * LiveView 时把另一条腿仍在使用的监听层拆掉。
   */
  private static listeningDemands: Set<string> = new Set<string>();

  /**
   * 宿主注入「事件往哪儿推」。
   *
   * 不直接 `import { Facet }`：`Facet` → `RequestHandler` → 本模块，
   * 再反向 import 就成环，而 ArkTS 上这个环真机会打崩冷启动
   * （见 `ConnectionToast` 的注释与 planning/242 §5.6）。
   *
   * 「挂到哪个窗口」不在这里 —— 那是 `TouchVisualizerOverlay` 的事，它已经有一份
   * 同款注入。同一件事只在一处注入，免得两份 windowProvider 指向不同窗口。
   */
  private static eventSender: ((eventName: string, data: Object) => void) | null = null;
  /** 挂到哪个窗口。与 `TouchVisualizerOverlay.configure` 同款注入（避免 import 环）。 */
  private static windowProvider: (() => window.Window | null) | null = null;

  /** 绑定的是宿主现有节点，不创建任何 ComponentContent / Overlay。 */
  private static boundRoot: FrameNode | null = null;
  /** 根节点所属 window；窗口替换时必须重新发现。 */
  private static boundWindow: window.Window | null = null;
  private static windowActive: boolean = true;
  private static applicationActive: boolean = true;
  private static lifecycleWindow: window.Window | null = null;
  private static windowEventCallback: ((event: window.WindowEventType) => void) | null = null;
  /** 是否存在真实消费 demand。 */
  private static wanted: boolean = false;
  private static attachRetries: number = 0;
  private static attachTimer: number = -1;

  /** 静音窗口截止时刻（本机 epoch 毫秒）。见 `mute`。 */
  private static mutedUntil: number = 0;

  // 单指跟踪状态。多指只跟第一根，见 `handleTouch`。
  private static activeFingerId: number = -1;
  private static currentTouchId: string | null = null;
  private static seq: number = 0;
  private static lastSentX: number = 0;
  private static lastSentY: number = 0;
  private static hasLastSent: boolean = false;
  /** 这一笔手势设备端画不画（`began` 时定，整笔沿用）。见 `report` 里 `drawn` 的注释。 */
  private static strokeDrawn: boolean = false;
  /** 上一个设备端拖尾点的时刻（ms，设备单调钟），绘制节流用。 */
  private static lastDotMs: number = 0;

  static configure(windowProvider: () => window.Window | null,
    eventSender: (eventName: string, data: Object) => void): void {
    DeviceTouchEmitter.windowProvider = windowProvider;
    DeviceTouchEmitter.eventSender = eventSender;
    DeviceTouchEmitter.windowActive = true;
    if (DeviceTouchEmitter.wanted && DeviceTouchEmitter.boundRoot === null) {
      DeviceTouchEmitter.attachRetries = 0;
      DeviceTouchEmitter.tryAttach();
    }
  }

  /**
   * 根据真实观察需求控制监听层。不能复用 `sources.device.show`：那个开关表达「设备端画不画」，
   * 这里表达「有没有 LiveView 消费人手触摸」，两者语义不同。
   *
   * SDK server 仍随 App 冷启；只有 Core/Gateway 下发真实消费需求后才给宿主已有根节点
   * 增加事件回调。不会插入全屏 Overlay，也不会在前后台切换时修改 UI 树。
   */
  static setListeningDemand(source: string, active: boolean): void {
    const hadDemand = DeviceTouchEmitter.listeningDemands.has(source);
    if (active) {
      DeviceTouchEmitter.listeningDemands.add(source);
    } else {
      DeviceTouchEmitter.listeningDemands.delete(source);
    }
    if (hadDemand === active) {
      if (active && DeviceTouchEmitter.boundRoot === null) DeviceTouchEmitter.tryAttach();
      return;
    }

    if (DeviceTouchEmitter.listeningDemands.size > 0) {
      DeviceTouchEmitter.install();
    } else {
      DeviceTouchEmitter.uninstall();
    }
    EventStore.shared().record('facet.deviceTouch.demand',
      Params.of('source', source).and('active', active)
        .and('demandCount', DeviceTouchEmitter.listeningDemands.size));
  }

  /** applicationStateChange 只关采集状态，不增删/显隐任何 ArkUI 节点。 */
  static setApplicationActive(active: boolean): void {
    DeviceTouchEmitter.applicationActive = active;
    if (!active) {
      DeviceTouchEmitter.endGesture();
    } else if (DeviceTouchEmitter.wanted) {
      DeviceTouchEmitter.tryAttach();
    }
  }

  /** 主窗口一创建就注册生命周期；根事件回调等真实 demand 到来后再绑定。 */
  static bindWindow(win: window.Window): void {
    if (DeviceTouchEmitter.boundWindow && DeviceTouchEmitter.boundWindow !== win) {
      DeviceTouchEmitter.detach();
    }
    DeviceTouchEmitter.windowActive = true;
    DeviceTouchEmitter.bindWindowLifecycle(win);
    if (DeviceTouchEmitter.wanted) DeviceTouchEmitter.tryAttach();
  }

  private static install(): void {
    DeviceTouchEmitter.wanted = true;
    DeviceTouchEmitter.attachRetries = 0;
    DeviceTouchEmitter.tryAttach();
    EventStore.shared().record('facet.deviceTouch.listening',
      Params.of('bound', DeviceTouchEmitter.boundRoot !== null).and('backend', 'root-frame-node'));
  }

  private static uninstall(): void {
    DeviceTouchEmitter.wanted = false;
    if (DeviceTouchEmitter.attachTimer !== -1) {
      clearTimeout(DeviceTouchEmitter.attachTimer);
      DeviceTouchEmitter.attachTimer = -1;
    }
    DeviceTouchEmitter.endGesture();
    DeviceTouchEmitter.detach();
  }

  /** SDK 完整停止时移除根节点回调。 */
  static dispose(): void {
    DeviceTouchEmitter.listeningDemands.clear();
    DeviceTouchEmitter.wanted = false;
    if (DeviceTouchEmitter.attachTimer !== -1) {
      clearTimeout(DeviceTouchEmitter.attachTimer);
      DeviceTouchEmitter.attachTimer = -1;
    }
    DeviceTouchEmitter.detach();
    DeviceTouchEmitter.unbindWindowLifecycle();
  }

  static isInstalled(): boolean {
    return DeviceTouchEmitter.boundRoot !== null;
  }

  /**
   * 「设备端绘制」这一档开/关时调（`setTouchVisualizer` 落地处）。
   *
   * 设备端绘制与人手触摸上报是两个独立需求。绘制配置只决定 `drawn`，不能顺手关闭监听。
   */
  static setDeviceOverlayActive(active: boolean): void {
    // 只留痕，不据此摘挂监听层。监听层由独立消费 demand 控制。
    EventStore.shared().record('facet.deviceTouch.overlayDemand',
      Params.of('deviceOverlay', active)
        .and('listening', DeviceTouchEmitter.wanted && DeviceTouchEmitter.boundRoot !== null));
  }

  /**
   * 注入回声静音：接下来 `durationMs` 内的物理触点不画、也不上报。
   *
   * server 在注入**之前**调这个（`setDeviceTouchMute`）。鸿蒙的注入走设备面
   * （hoscrcpy / hdc-uitest，见 planning/256），在 OS 层产生的**就是真实触摸** ——
   * 这一层根本分不清「是人手还是我们自己注入的」。不打招呼的话，用户在 LiveView 上
   * 拖一下，设备端会把它当人手再画一遍，屏幕上多出一条慢半拍的回声。
   *
   * 按收到的时刻起算，不用绝对时间：两端时钟不同源，传截止时刻还得先对表。
   */
  static mute(durationMs: number): void {
    if (!(durationMs > 0)) return;
    DeviceTouchEmitter.mutedUntil = Date.now() + durationMs;
  }

  // ─────────────── 触摸处理 ───────────────

  /**
   * 顺序照 iOS（`DeviceTouchEmitter.swift`）：静音 → 铸 id → 丢孤儿 → 死区 → 画 → 报。
   * 每一步的位置都是有理由的，别重排：
   *
   * - **静音必须在最前**，早于铸 `touchId`。否则静音窗口结束时会拿一个「没有 began 的
   *   半截」继续画。
   * - **孤儿判定在死区之前**：没见过 `began` 的 `moved/ended`（手势被系统劫走、监听层
   *   中途挂上）要整条丢掉，画出没有起点的半截比不画更误导。
   * - **死区只作用于 `moved`**：`began`/`ended` 无条件发，否则原地短按会整笔消失。
   */
  private static handleTouch(event: TouchEvent): void {
    if (!DeviceTouchEmitter.wanted
      || !DeviceTouchEmitter.windowActive
      || !DeviceTouchEmitter.applicationActive) return;
    const changed: TouchObject[] = event.changedTouches;
    if (!changed || changed.length === 0) return;

    // ① 静音窗口内整笔当没发生。
    if (Date.now() < DeviceTouchEmitter.mutedUntil) return;

    // `TouchEvent.timestamp` 是自启动起算的**纳秒**，换成毫秒。
    const tsMs: number = event.timestamp / 1000000;

    if (event.type === TouchType.Down) {
      // ② 多指只跟第一根：已经在一笔手势里就无视后续手指的按下。不去猜捏合/旋转 ——
      //    远端要的是「有人在动这台设备」，第一根手指足以表达，而多指语义在
      //    `DeviceTouchEvent` 的 wire 契约里根本没有位置（一个 touchId 一条轨迹）。
      if (DeviceTouchEmitter.currentTouchId !== null) return;
      DeviceTouchEmitter.beginGesture(changed[0]);
      DeviceTouchEmitter.report('began', changed[0], tsMs);
      return;
    }

    const touchId = DeviceTouchEmitter.currentTouchId;
    if (touchId === null) return; // ③ 孤儿 moved/ended

    if (event.type === TouchType.Move) {
      // `changedTouches` 在多指下可能不含我们跟的那根，要按 id 去 `touches` 里找。
      const finger = DeviceTouchEmitter.findActiveFinger(event);
      if (!finger) return;
      // ④ 死区
      if (DeviceTouchEmitter.hasLastSent
        && Math.abs(finger.displayX - DeviceTouchEmitter.lastSentX) < MIN_MOVE_DELTA_VP
        && Math.abs(finger.displayY - DeviceTouchEmitter.lastSentY) < MIN_MOVE_DELTA_VP) {
        return;
      }
      DeviceTouchEmitter.report('moved', finger, tsMs);
      return;
    }

    // Up / Cancel —— 只认我们跟的那根手指抬起。
    if (changed[0].id !== DeviceTouchEmitter.activeFingerId) return;
    const phase: string = event.type === TouchType.Up ? 'ended' : 'cancelled';
    DeviceTouchEmitter.report(phase, changed[0], tsMs);
    DeviceTouchEmitter.endGesture();
  }

  private static beginGesture(t: TouchObject): void {
    DeviceTouchEmitter.seq++;
    DeviceTouchEmitter.activeFingerId = t.id;
    DeviceTouchEmitter.currentTouchId = `dev-${Date.now()}-${DeviceTouchEmitter.seq}`;
    DeviceTouchEmitter.hasLastSent = false;
  }

  private static endGesture(): void {
    DeviceTouchEmitter.currentTouchId = null;
    DeviceTouchEmitter.activeFingerId = -1;
    DeviceTouchEmitter.hasLastSent = false;
    DeviceTouchEmitter.strokeDrawn = false;
  }

  private static findActiveFinger(event: TouchEvent): TouchObject | null {
    const all: TouchObject[] = event.touches;
    if (all) {
      for (const t of all) {
        if (t.id === DeviceTouchEmitter.activeFingerId) return t;
      }
    }
    const changed: TouchObject[] = event.changedTouches;
    if (changed) {
      for (const t of changed) {
        if (t.id === DeviceTouchEmitter.activeFingerId) return t;
      }
    }
    return null;
  }

  /**
   * 画一笔（若配置要求）+ 推一条事件。
   *
   * **坐标用 `displayX/displayY`**（屏幕 vp）而不是组件相对的 `x/y`：`DeviceTouchEvent`
   * 的契约是「与 `InputCommand` 同一坐标系」，而鸿蒙的注入坐标就是屏幕 vp。用组件相对
   * 坐标的话，非沉浸式窗口下整条轨迹会偏上一个状态栏 —— 2026-08-18 实测这台机
   * `displayY - y == 38vp == avoidTop`（planning/258 §5.4，同一个数正是 38vp 那个 bug 的来源）。
   *
   * `t` 用 `event.timestamp`（自启动起算的纳秒，**单调**）而不是 `Date.now()`：
   * 契约写的就是设备侧单调时钟，用于丢弃乱序。
   */
  private static report(phase: string, t: TouchObject, tsMs: number): void {
    const touchId = DeviceTouchEmitter.currentTouchId;
    if (touchId === null) return;
    const x: number = t.displayX;
    const y: number = t.displayY;
    DeviceTouchEmitter.lastSentX = x;
    DeviceTouchEmitter.lastSentY = y;
    DeviceTouchEmitter.hasLastSent = true;

    /**
     * 设备端也画一笔（`sources.device.show` 允许时）。
     *
     * 人手监听已绑定宿主根 FrameNode；这里只有绘制层会使用 OverlayManager。
     *
     * **画在设备端才进得了录屏**：录制录的是设备画面（`RecordEngine` 从 broker 拿视频帧），
     * 浏览器画的那条不在帧里。这也是设备端绘制真正的用途 —— 不是给拿着手机的人看
     * （他看得见自己的手指），而是让轨迹进到视频、能录能回放。
     *
     * **上报一条不少，只节流绘制**（见 `DEVICE_DOT_MIN_GAP_MS`）。
     */
    if (phase === 'began') {
      const command: Record<string, Object> = { 'touchId': touchId, 'x': x, 'y': y };
      DeviceTouchEmitter.strokeDrawn = drawTouchVisualizer('touchBegan', command, 'device');
      DeviceTouchEmitter.lastDotMs = tsMs;
    } else if (DeviceTouchEmitter.strokeDrawn
      && (phase !== 'moved' || tsMs - DeviceTouchEmitter.lastDotMs >= DEVICE_DOT_MIN_GAP_MS)) {
      const command: Record<string, Object> = { 'touchId': touchId, 'x': x, 'y': y };
      // ended / cancelled 都按抬手收尾，画头点标出松手位置
      drawTouchVisualizer(phase === 'moved' ? 'touchMoved' : 'touchEnded', command, 'device');
      DeviceTouchEmitter.lastDotMs = tsMs;
    }

    const sender = DeviceTouchEmitter.eventSender;
    if (!sender) return;
    const payload: Record<string, Object> = {
      'touchId': touchId,
      'phase': phase,
      'x': x,
      'y': y,
      /**
       * **`drawn` 的单位是一笔手势，不是一个采样点。**
       *
       * server 拿它做「设备端画了就别再推给 Web」的二选一（`notifyDeviceTouch`），而那个
       * 决定的正确粒度就是整笔：按采样点填的话，被节流掉的 `moved` 会是 false，于是 Web
       * 补画一段、设备画一段，**同一条轨迹被两边各画一半** —— 正是 `drawn` 要防的重影，
       * 只是换了个形状。
       *
       * 取值是**实际画成了没有**（`began` 那一笔的返回值），不是「配置允许画」的意图：
       * `drawTouchVisualizer` 把「拿不到 UIContext（App 在后台）/ 浮层失败」都算成 false，
       * 于是「想画但没画成」不会被误判成「画过了」而两边都不出现 —— protocol 的
       * `DeviceTouchEvent.drawn` 注释点名担心的正是这个盲区。iOS 那边填的仍是意图。
       */
      'drawn': DeviceTouchEmitter.strokeDrawn,
      't': Math.round(tsMs),
    };
    sender(DeviceTouchEmitter.EVENT_NAME, payload);
  }

  // ─────────────── 根节点绑定 ───────────────

  private static tryAttach(): void {
    if (!DeviceTouchEmitter.wanted) return;
    if (!DeviceTouchEmitter.windowActive || !DeviceTouchEmitter.applicationActive) return;
    const current = DeviceTouchEmitter.boundRoot;
    if (current !== null && current.isAttached()) return;
    if (current !== null) DeviceTouchEmitter.detach();
    if (DeviceTouchEmitter.attachTimer !== -1) {
      clearTimeout(DeviceTouchEmitter.attachTimer);
      DeviceTouchEmitter.attachTimer = -1;
    }
    if (DeviceTouchEmitter.attach()) return;
    DeviceTouchEmitter.attachRetries++;
    if (DeviceTouchEmitter.attachRetries > ATTACH_RETRY_MAX) {
      EventStore.shared().record('facet.deviceTouch.installFailed',
        Params.of('reason', 'no attached root FrameNode').and('retries', DeviceTouchEmitter.attachRetries));
      return;
    }
    DeviceTouchEmitter.attachTimer = setTimeout(() => {
      DeviceTouchEmitter.attachTimer = -1;
      DeviceTouchEmitter.tryAttach();
    }, ATTACH_RETRY_MS);
  }

  private static attach(): boolean {
    const win = DeviceTouchEmitter.resolveWindow();
    const uiContext = win ? DeviceTouchEmitter.uiContextOf(win) : null;
    if (!win || !uiContext) return false;
    if (DeviceTouchEmitter.boundWindow !== null && DeviceTouchEmitter.boundWindow !== win) {
      DeviceTouchEmitter.detach();
    }
    const root = DeviceTouchEmitter.resolveRootFrameNode(uiContext);
    if (root === null) return false;
    const callback = (event: TouchEvent): void => {
      DeviceTouchEmitter.handleTouch(event);
    };
    try {
      root.commonEvent.setOnTouch(callback);
      DeviceTouchEmitter.boundRoot = root;
      DeviceTouchEmitter.boundWindow = win;
      DeviceTouchEmitter.bindWindowLifecycle(win);
      DeviceTouchEmitter.attachRetries = 0;
      EventStore.shared().record('facet.deviceTouch.source',
        Params.of('backend', 'root-frame-node').and('bound', true)
          .and('rootType', root.getNodeType()).and('rootUniqueId', root.getUniqueId()));
      return true;
    } catch (e) {
      EventStore.shared().record('facet.deviceTouch.installFailed', Params.of('reason', `${e}`));
      console.error(`[facet] deviceTouch root listener attach failed: ${e}`);
      return false;
    }
  }

  private static detach(): void {
    const root = DeviceTouchEmitter.boundRoot;
    DeviceTouchEmitter.boundRoot = null;
    DeviceTouchEmitter.boundWindow = null;
    DeviceTouchEmitter.endGesture();
    if (!root) return;
    try {
      root.commonEvent.setOnTouch(undefined);
    } catch (_) {
      // 根节点/窗口已销毁，无需继续清理。
    }
  }

  private static bindWindowLifecycle(win: window.Window): void {
    if (DeviceTouchEmitter.lifecycleWindow === win && DeviceTouchEmitter.windowEventCallback) return;
    DeviceTouchEmitter.unbindWindowLifecycle();
    const callback = (event: window.WindowEventType): void => {
      if (event === window.WindowEventType.WINDOW_INACTIVE
        || event === window.WindowEventType.WINDOW_HIDDEN) {
        DeviceTouchEmitter.windowActive = false;
        DeviceTouchEmitter.endGesture();
      } else if (event === window.WindowEventType.WINDOW_DESTROYED) {
        DeviceTouchEmitter.windowActive = false;
        DeviceTouchEmitter.detach();
        DeviceTouchEmitter.unbindWindowLifecycle();
      } else if (event === window.WindowEventType.WINDOW_ACTIVE
        || event === window.WindowEventType.WINDOW_SHOWN) {
        DeviceTouchEmitter.windowActive = true;
        if (DeviceTouchEmitter.wanted) DeviceTouchEmitter.tryAttach();
      }
    };
    try {
      win.on('windowEvent', callback);
      DeviceTouchEmitter.lifecycleWindow = win;
      DeviceTouchEmitter.windowEventCallback = callback;
    } catch (e) {
      EventStore.shared().record('facet.deviceTouch.windowEventFailed',
        Params.of('phase', 'bind').and('error', `${e}`));
    }
  }

  private static unbindWindowLifecycle(): void {
    const win = DeviceTouchEmitter.lifecycleWindow;
    const callback = DeviceTouchEmitter.windowEventCallback;
    DeviceTouchEmitter.lifecycleWindow = null;
    DeviceTouchEmitter.windowEventCallback = null;
    if (!win || !callback) return;
    try {
      win.off('windowEvent', callback);
    } catch (_) {
      // 窗口已销毁，无需继续清理
    }
  }

  /** Inspector 根本身没有 FrameNode；选择其第一个仍 attached 的业务顶层子节点。 */
  private static resolveRootFrameNode(uiContext: UIContext): FrameNode | null {
    try {
      const tree = getInspectorTree() as Record<string, Object>;
      const childrenValue = tree['$children'];
      if (childrenValue === undefined || childrenValue === null) return null;
      const children = childrenValue as Record<string, Object>[];
      for (const child of children) {
        const idValue = child['$ID'];
        if (idValue === undefined || idValue === null) continue;
        const uniqueId = Number(idValue);
        if (isNaN(uniqueId)) continue;
        const node = uiContext.getFrameNodeByUniqueId(uniqueId);
        if (node !== null && node.isAttached()) return node;
      }
    } catch (_) {}
    return null;
  }

  private static resolveWindow(): window.Window | null {
    const provider = DeviceTouchEmitter.windowProvider;
    if (!provider) return null;
    try {
      return provider();
    } catch (_) {
      return null;
    }
  }

  private static uiContextOf(win: window.Window): UIContext | null {
    try {
      return win.getUIContext();
    } catch (_) {
      // 页面还没 loadContent 完就没有 UIContext——这一拍挂不上，重试会再来。
      return null;
    }
  }

  /** 测试用：复位全部状态。 */
  static resetForTesting(): void {
    DeviceTouchEmitter.dispose();
    DeviceTouchEmitter.windowActive = true;
    DeviceTouchEmitter.applicationActive = true;
    DeviceTouchEmitter.mutedUntil = 0;
    DeviceTouchEmitter.seq = 0;
    DeviceTouchEmitter.endGesture();
  }
}
