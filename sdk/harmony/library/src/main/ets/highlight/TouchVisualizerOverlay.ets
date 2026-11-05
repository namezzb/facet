import { UIContext, ComponentContent, window, componentUtils } from '@kit.ArkUI';
import { EventStore, Params } from '../EventStore';

/** 浮层根节点 id —— 用来量它自己的屏幕原点，见 `resolveOffsetY`。 */
const DOTS_ROOT_ID: string = 'facet-touch-dots-root';

/**
 * 驱动重绘的 AppStorage key。
 *
 * **为什么不是 `ComponentContent.update(params)`**（2026-08-18 实测，planning/258 §5.7）：
 * 这一层为了连续绘制轨迹只挂一次，于是每次落点都走 `update()` 而不是新建节点 ——
 * 而 `update()` 在没有别的东西驱动出帧时**不会自己刷出来**：单击（agent 注入的与人手的都算）
 * 彻底不显示，只有持续拖动因为 App 自己在出帧才看得见。
 * 换成 `@StorageLink` 的状态变更来驱动 `build()`，重绘就不再依赖运气。
 */
/**
 * 一个仍然活着的触点。`id` 兼作 ForEach 的 key。
 *
 * `hollow` 是**与 Web 对齐的语义**：起点空心、终点实心
 * （Web `.swipeTrailOrigin { fill: none }` vs `.swipeTrailHead { fill }`）。
 */
interface TouchDotSpec {
  id: number;
  x: number;
  y: number;
  size: number;
  color: string;
  opacity: number;
  hollow: boolean;
  border: number;
}

/** 全局 @Builder 只能收一个参数，所以打成一个 interface（与 ConnectionToast 同）。 */
interface TouchDotsParams {
  dots: TouchDotSpec[];
  /** 浮层内容区相对屏幕原点的偏移（vp），见 `resolveOffsetY`。 */
  offsetY: number;
  /**
   * 横向同理（2026-10-03 补）：悬浮窗 / 左右分屏时窗口左缘不在屏幕原点，只减 Y 的话触点横向偏一个窗口原点。
   * 优先用量到的值（浮层自己的 `screenOffset.x`）；没量到时退到窗口左缘，见 `resolveOffsetX`。
   */
  offsetX: number;
}

/**
 * 触点绘制层。人手触摸监听已改为绑定宿主现有根 FrameNode，不再占用 OverlayManager，
 * 因此本层只负责像素绘制，二者不存在 Overlay 层级竞争（planning/258 §5.10 / §6.7）。
 *
 * `hitTestBehavior(Transparent)` = 自身响应 + 不阻塞兄弟节点，是**功能要求**：
 * 这一层一旦吃掉触摸，宿主 App 就变成「点哪儿都没反应」，比不做严重得多
 * （已正向验过：同一批手势期间 App 自己的 `Scroll drag` 照常出现，列表真的滚了）。
 *
 * `offsetY` 是**坐标要求**：进来的 x/y 是屏幕坐标（Web/CLI 看到的 LiveView 就是整屏），
 * 而浮层内容区**未必**从屏幕原点开始。`expandSafeArea` 试过，对 OverlayManager 的
 * ComponentContent 不生效，只能把偏移量出来减掉。
 *
 * **量哪个数是这里唯一容易搞错的地方**（2026-08-18 修）：曾经减的是状态栏 avoid area。
 * 那在**非沉浸式**窗口里恰好等于内容区原点（demo 实测两者都是 38vp，减对了），
 * 但沉浸式窗口的内容区起点**就是屏幕原点**，avoid area 仍报 38 —— 于是每个点整体偏上
 * 一个状态栏（优酷实测：目标 y=100 画在 62、目标 y=700 画在 661，x 分毫不差）。
 * 根因是把一个随宿主窗口配置变化的量当成了设备常量。现在量**浮层自己**的
 * `screenOffset.y`，两种窗口模式下都是真值 —— 教训正是别再推断。
 */
@Builder
function touchDotsLayer(params: TouchDotsParams) {
  Stack() {
    /**
     * **扁平一层 ForEach + 绝对定位，别嵌套。**
     *
     * 2026-08-19 试过「每条轨迹一个嵌套 Stack，内含 `Polyline` + 起止两个 `Circle`」——
     * 那是与 Web 完全一致的画法（折线 + 空心起点 + 实心终点），但在这台机器上**渲染不出来**：
     * `drawn=true`、屏幕上一个像素都没有。而这个扁平结构是今天唯一反复验证过能渲染的。
     * 所以视觉对齐退到「形状对齐」：起点空心、终点实心、中间小点串成轨迹。
     * 折线本身留到 ArkUI 那边的渲染行为搞清楚之后再补（planning/258 §5.7.1 同一类问题）。
     */
    ForEach(params.dots, (dot: TouchDotSpec) => {
      Circle()
        .width(dot.size)
        .height(dot.size)
        .fill(dot.hollow ? Color.Transparent : dot.color)
        .stroke(dot.color)
        .strokeWidth(dot.border)
        .opacity(dot.opacity)
        .position({ x: dot.x - params.offsetX - dot.size / 2, y: dot.y - params.offsetY - dot.size / 2 })
    }, (dot: TouchDotSpec) => `${dot.id}`)
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent)
  .id(DOTS_ROOT_ID)
}

/**
 * HarmonyOS 的设备端触点绘制（planning/32 · 219 · 243）。
 *
 * ## 载体为什么不是 `window.createWindow(TYPE_FLOAT)`
 *
 * 初版沿用 `HighlightOverlay` 的 TYPE_FLOAT 子窗，**在真机上从来没画出来过**：
 * 2026-08-16 在 ALN-AL00（HarmonyOS 6.1）抓到失败原文
 *
 * ```
 * E .../com.facet.demo/JSAPP: [facet] touch overlay createWindow failed:
 *   Error: This window state is abnormal.Create window failed
 * ```
 *
 * `TYPE_FLOAT` 是系统级悬浮窗，要 `ohos.permission.SYSTEM_FLOAT_WINDOW`
 * （system_basic 等级，普通应用签不到）。SDK 与 demo 都只声明了 INTERNET，
 * 于是每一次 `createWindow` 都被拒——而失败只走 `console.error`，
 * 表面上「配置到了 SDK、`drew` 也记了」，屏幕上却什么都没有。
 *
 * 换成 `UIContext.getOverlayManager()`：这是 ArkUI 给应用自己用的浮层通道，
 * 不需要任何权限，坐标系就是窗口内容区（与输入命令的 vp 坐标同一套），
 * 且天然随窗口生命周期回收。`ConnectionToast` 用的 `ComponentContent` 是同一套东西，
 * 已在这台机器上验证过。
 *
 * ## 与另两端的差异（有意为之）
 *
 * 每个触点是一个独立小圆点而不是一条 Path 轨迹：流式拖动沿途落一串小点，
 * 视觉上仍能读出方向。iOS/Android 那边画的是折线 + 头点。
 *
 * 每个点都带**自愈超时**：`touchEnded` 不保证会到（掉线/切后台/页面重建都会丢），
 * 一个不消失的浮层比没有浮层更糟。
 */
export class TouchVisualizerOverlay {
  /**
   * 宿主注入「去哪儿画」。
   *
   * 不直接 `import { Facet }`：`Facet` → `WebSocketServer` →
   * `transport/TouchVisualizerDraw` → 本模块，再反向 import 就成环，
   * 而 ArkTS 上这个环真机会打崩冷启动（见 ConnectionToast 的注释）。
   */
  private static windowProvider: (() => window.Window | null) | null = null;

  private static dots: TouchDotSpec[] = [];
  private static timers: Map<number, number> = new Map();
  private static nextDotId: number = 1;


  private static content: ComponentContent<TouchDotsParams> | null = null;
  /**
   * content 绑死在创建它的那个 UIContext 上（remove/dispose 要用同一个）。
   *
   * **但它不能当「载体换没换」的判据** —— `getUIContext()` 每次返回新包装对象，
   * 拿它比身份会导致每拍重建，见 `sync()` 里那段。判据用 `boundWindow`。
   */
  private static boundContext: UIContext | null = null;
  /** 挂载时用的 window 对象 —— 稳定引用，作为「载体换没换」的唯一判据。 */
  private static boundWindow: window.Window | null = null;
  /** 上一次绘制失败的原因（没有失败则为 null），随 `drew` 事件回传给 CLI。 */
  private static lastError: string | null = null;
  /**
   * 量到的浮层内容区屏幕 Y 原点（vp）。null = 还没量到，这一拍先用推断值兜。
   *
   * 缓存起来是因为它只随窗口配置变化，而节点要先布局完才量得到 —— 每个点都重新量
   * 既拿不到（首个点时节点刚建）也没必要。
   *
   * 作废时机是 `detach()` 与每一串点的开头（`spawn`），作废后由 `sync()` 重新安排一次测量，
   * 于是宿主中途切沉浸式/旋转/分屏都能跟上（那个量随窗口配置变，不是设备常量）。
   */
  private static measuredOffsetY: number | null = null;
  /** 与 `measuredOffsetY` 同一次量出来、同一时机作废（见 `offsetX` 的说明）。 */
  private static measuredOffsetX: number | null = null;
  /** 已排了一次测量还没落地（含 0 尺寸重试中），别再叠一份。 */
  private static measurementPending: boolean = false;
  /** 节点还没布局完（量到 0 尺寸）时的重试间隔与次数：约一帧一次，最多 10 帧。 */
  private static readonly OFFSET_MEASURE_RETRY_MS: number = 16;
  private static readonly OFFSET_MEASURE_MAX_ATTEMPTS: number = 10;
  /** 浮层当前是否可见（`show`/`hide` 的影子状态，避免重复调用）。 */
  private static visible: boolean = false;

  /** 终点/离散点：实心圆直径。与 Web 的 `TRAIL_HEAD_PT = 26` 同值。 */
  private static readonly DOT_SIZE: number = 26;
  /** 起点：空心圆直径。与 Web 的 `TRAIL_ORIGIN_PT = 20` 同值。 */
  private static readonly ORIGIN_SIZE: number = 20;
  /** 轨迹途经点直径，比两头小，读起来像拖尾。 */
  private static readonly TRAIL_DOT_SIZE: number = 10;
  /** 描边宽度：起点 3、终点 2 —— 与 Web 的 `strokeWidth` 同值。 */
  private static readonly ORIGIN_BORDER: number = 3;
  private static readonly HEAD_BORDER: number = 2;
  /**
   * 单点存活时长。
   *
   * 取 900ms 与 iOS（0.9s 的点击标记动画）、Android（`WebSocketServer.kt` 里同样的 900L）对齐——
   * 触点在三端存在的时间是**同一件产品行为**，不该各说各话。
   * 初版取 420ms 是「不糊成一片」的直觉值，代价是人眼常常来不及看见，
   * 取证时更是几乎抓不到（10fps 的流采样间隔就和它同量级）。
   * 拖动糊不糊由 TRAIL_DOT 的小尺寸与 MAX_DOTS 控制，不该靠缩短头点寿命来解决。
   */
  private static readonly DOT_TTL_MS: number = 900;
  private static readonly TRAIL_TTL_MS: number = 700;
  /** 同时存在的触点上限——长拖动会无节制堆节点。 */
  private static readonly MAX_DOTS: number = 24;

  static configure(windowProvider: () => window.Window | null): void {
    TouchVisualizerOverlay.windowProvider = windowProvider;
  }

  /** 落一个**实心**头点（tap / 抬手点）。与 Web `.swipeTrailHead` 对齐。 */
  static showDot(x: number, y: number, colorHex: string, opacity: number): void {
    TouchVisualizerOverlay.spawn(x, y, colorHex, opacity,
      TouchVisualizerOverlay.DOT_SIZE, TouchVisualizerOverlay.DOT_TTL_MS,
      false, TouchVisualizerOverlay.HEAD_BORDER);
  }

  /** 落一个**空心**起点。与 Web `.swipeTrailOrigin { fill: none }` 对齐。 */
  static showOriginDot(x: number, y: number, colorHex: string, opacity: number): void {
    TouchVisualizerOverlay.spawn(x, y, colorHex, opacity,
      TouchVisualizerOverlay.ORIGIN_SIZE, TouchVisualizerOverlay.DOT_TTL_MS,
      true, TouchVisualizerOverlay.ORIGIN_BORDER);
  }

  /** 落一个轨迹途经点（流式 move 用）。 */
  static showTrailDot(x: number, y: number, colorHex: string, opacity: number): void {
    TouchVisualizerOverlay.spawn(x, y, colorHex, opacity,
      TouchVisualizerOverlay.TRAIL_DOT_SIZE, TouchVisualizerOverlay.TRAIL_TTL_MS,
      false, 0);
  }

  /** 清掉所有触点与轨迹（stop / 切后台 / 配置改为非 sdk-overlay 时调）。 */
  static clear(): void {
    TouchVisualizerOverlay.timers.forEach((timerId: number) => {
      clearTimeout(timerId);
    });
    TouchVisualizerOverlay.timers.clear();
    TouchVisualizerOverlay.dots = [];
    TouchVisualizerOverlay.sync();
  }

  /** 排障用：上一次绘制失败的原因（没有失败则为 null）。 */
  static getLastError(): string | null {
    return TouchVisualizerOverlay.lastError;
  }

  private static spawn(x: number, y: number, colorHex: string, opacity: number,
    size: number, ttlMs: number, hollow: boolean, border: number): void {
    // 一串点的开头重量一次浮层原点：那个量随宿主窗口配置变（切沉浸式/旋转/分屏），
    // 而这一层现在常驻，`detach()` 不再是它的作废时机（38vp 那个 bug 的教训）。
    if (TouchVisualizerOverlay.dots.length === 0) {
      TouchVisualizerOverlay.measuredOffsetY = null;
      TouchVisualizerOverlay.measuredOffsetX = null;
    }
    TouchVisualizerOverlay.enforceLimit();

    const dotId = TouchVisualizerOverlay.nextDotId;
    TouchVisualizerOverlay.nextDotId++;
    const dot: TouchDotSpec = {
      id: dotId, x: x, y: y, size: size, color: colorHex, opacity: opacity,
      hollow: hollow, border: border,
    };
    TouchVisualizerOverlay.dots.push(dot);
    const timerId = setTimeout(() => {
      TouchVisualizerOverlay.remove(dotId);
    }, ttlMs);
    TouchVisualizerOverlay.timers.set(dotId, timerId);
    TouchVisualizerOverlay.sync();
  }

  /** 超上限时先摘最老的，避免长拖动把节点堆爆。 */
  private static enforceLimit(): void {
    while (TouchVisualizerOverlay.dots.length >= TouchVisualizerOverlay.MAX_DOTS) {
      const oldest = TouchVisualizerOverlay.dots[0];
      if (!oldest) return;
      TouchVisualizerOverlay.remove(oldest.id);
    }
  }

  private static remove(dotId: number): void {
    const timerId = TouchVisualizerOverlay.timers.get(dotId);
    if (timerId !== undefined) {
      clearTimeout(timerId);
      TouchVisualizerOverlay.timers.delete(dotId);
    }
    const next: TouchDotSpec[] = [];
    for (const dot of TouchVisualizerOverlay.dots) {
      if (dot.id !== dotId) next.push(dot);
    }
    TouchVisualizerOverlay.dots = next;
    TouchVisualizerOverlay.sync();
  }

  /**
   * 把当前 dots 推到浮层：没有点就摘掉整层，有点就建/更新。
   *
   * 空了要真的摘掉，而不是留一个空 Stack —— 铺满窗口的常驻节点即便透明也会进
   * 每一帧的布局与命中测试，长期挂着是净开销。
   */
  /**
   * 把当前 dots 推到浮层。
   *
   * ## 挂一次、之后只切显示/隐藏（planning/258 §5.7.1）
   *
   * 之前所有尝试都靠 `addComponentContent` / `removeComponentContent` 来切换层，六种组合
   * 全败（§5.7）。这一版换成 `showComponentContent` / `hideComponentContent`：
   *
   * - **节点只挂一次、永不摘** —— 「插层」这个动作本身是饿死人手监听层的元凶，不插就没这事；
   * - **`hide` → `update` → `show` 顺序推参数** —— `update()` 单独用时在已挂载节点上不保证
   *   出帧（§5.7 现象 2），而 `show` 是一次显式的可见性变更，指望它顺带把帧带出来。
   *
   * 空了就 `hide` 而不是摘层：常驻一个隐藏节点的代价 §5.3 实测为零，而摘层会重新引入插层。
   */
  private static sync(): void {
    const win = TouchVisualizerOverlay.resolveWindow();
    const uiContext = win ? TouchVisualizerOverlay.uiContextOf(win) : null;
    if (!win || !uiContext) {
      TouchVisualizerOverlay.lastError = 'no UIContext (window not ready or app in background)';
      return;
    }
    // 换**窗口**才重建。别比 `getUIContext()` 的返回对象 —— 它每次都是新的，
    // 拿它当身份会每拍重建；配上常驻更会变成 setTimeout(0) 死循环，watchdog 直接杀 App（§5.7）。
    if (TouchVisualizerOverlay.boundWindow !== null
      && TouchVisualizerOverlay.boundWindow !== win) {
      TouchVisualizerOverlay.detach();
    }

    const params: TouchDotsParams = {
      dots: TouchVisualizerOverlay.dots.slice(),
      offsetY: TouchVisualizerOverlay.resolveOffsetY(win, uiContext),
      offsetX: TouchVisualizerOverlay.resolveOffsetX(win, uiContext),
    };
    try {
      const manager = uiContext.getOverlayManager();
      let content = TouchVisualizerOverlay.content;
      if (content === null) {
        content = new ComponentContent(uiContext, wrapBuilder(touchDotsLayer), params);
        manager.addComponentContent(content);
        TouchVisualizerOverlay.content = content;
        TouchVisualizerOverlay.boundContext = uiContext;
        TouchVisualizerOverlay.boundWindow = win;
        TouchVisualizerOverlay.visible = true;
        EventStore.shared().record('facet.touchOverlay.mounted',
          Params.of('dots', params.dots.length));
        // 刚建的节点还没布局完，量不到自己的屏幕原点 —— 下一拍补量并就地纠正。
        TouchVisualizerOverlay.scheduleOffsetMeasurement();
        TouchVisualizerOverlay.lastError = null;
        return;
      }

      if (params.dots.length === 0) {
        if (TouchVisualizerOverlay.visible) {
          manager.hideComponentContent(content);
          TouchVisualizerOverlay.visible = false;
        }
        TouchVisualizerOverlay.lastError = null;
        return;
      }

      // hide → update → show：见方法注释，指望 `show` 把这一帧带出来。
      if (TouchVisualizerOverlay.visible) {
        manager.hideComponentContent(content);
        TouchVisualizerOverlay.visible = false;
      }
      content.update(params);
      manager.showComponentContent(content);
      TouchVisualizerOverlay.visible = true;
      // 常驻层上一串新点开头 `spawn` 作废了量到的原点：这一拍先用推断值画，同时补量。
      if (TouchVisualizerOverlay.measuredOffsetY === null) {
        TouchVisualizerOverlay.scheduleOffsetMeasurement();
      }
      TouchVisualizerOverlay.lastError = null;
    } catch (e) {
      TouchVisualizerOverlay.lastError = `overlay sync failed: ${e}`;
      console.error(`[facet] touch overlay sync failed: ${e}`);
    }
  }

  /**
   * 浮层内容区顶边相对屏幕原点的距离（vp）。
   *
   * **优先用量到的值**（`measuredOffsetY`，来自浮层自己的 `screenOffset.y`）：它在沉浸式与
   * 非沉浸式下都是真值。还没量到时才退到推断 —— 而推断也不用裸的 avoid area：
   * 沉浸式窗口的内容区起点就是屏幕原点，此时该减 0。这个兜底只作用于「刚挂上的第一拍」。
   */
  private static resolveOffsetY(win: window.Window, uiContext: UIContext): number {
    const measured = TouchVisualizerOverlay.measuredOffsetY;
    if (measured !== null) return measured;
    try {
      if (win.getWindowProperties().isLayoutFullScreen) return 0;
    } catch (_) {
      // 读不到属性就按非沉浸式走，与旧行为一致
    }
    return TouchVisualizerOverlay.topInsetVp(win, uiContext);
  }

  /** 横向推断值：窗口左缘（全宽窗口为 0）。只在还没量到时用，与 `resolveOffsetY` 同一套优先级。 */
  private static resolveOffsetX(win: window.Window, uiContext: UIContext): number {
    const measured = TouchVisualizerOverlay.measuredOffsetX;
    if (measured !== null) return measured;
    try {
      return uiContext.px2vp(win.getWindowProperties().windowRect.left);
    } catch (_) {
      return 0;
    }
  }

  /**
   * 量浮层根节点的屏幕原点。**没布局完的节点不算量到**：`getRectangleById` 对它回 0 尺寸、
   * 0 原点，不抛错 —— 2026-10-03 在 XYAO-W00（平板、非沉浸式）上实测，挂载后下一拍量到的就是
   * `size=0 screenOffset=(0,0)`，这个 0 被当真值存下，推断出的 38.7vp 状态栏反而用不上，
   * agent 触点于是整体下移一个状态栏。现在 0 尺寸就隔一拍再量，量不到就留着推断值。
   */
  private static scheduleOffsetMeasurement(attempt: number = 0): void {
    if (attempt === 0) {
      if (TouchVisualizerOverlay.measurementPending) return;
      TouchVisualizerOverlay.measurementPending = true;
    }
    setTimeout(() => {
      const uiContext = TouchVisualizerOverlay.boundContext;
      // 守卫用 content 在不在，**不能比 uiContext 对象**（每次 getUIContext() 都是新对象，
      // 见 sync() 里那段死循环的记录）。这一拍之间整层被摘掉就别再量了。
      if (uiContext === null || TouchVisualizerOverlay.content === null) {
        TouchVisualizerOverlay.measurementPending = false;
        return;
      }
      let info: componentUtils.ComponentInfo;
      try {
        info = uiContext.getComponentUtils().getRectangleById(DOTS_ROOT_ID);
      } catch (_) {
        TouchVisualizerOverlay.measurementPending = false;
        return; // 量不到就继续用推断值，不要把它当成 0
      }
      if (info.size.width <= 0 || info.size.height <= 0) {
        if (attempt + 1 < TouchVisualizerOverlay.OFFSET_MEASURE_MAX_ATTEMPTS) {
          TouchVisualizerOverlay.scheduleOffsetMeasurement(attempt + 1);
        } else {
          TouchVisualizerOverlay.measurementPending = false;
        }
        return;
      }
      TouchVisualizerOverlay.measurementPending = false;
      const offsetY = uiContext.px2vp(info.screenOffset.y);
      const offsetX = uiContext.px2vp(info.screenOffset.x);
      if (TouchVisualizerOverlay.measuredOffsetY === offsetY
        && TouchVisualizerOverlay.measuredOffsetX === offsetX) {
        return;
      }
      TouchVisualizerOverlay.measuredOffsetY = offsetY;
      TouchVisualizerOverlay.measuredOffsetX = offsetX;
      TouchVisualizerOverlay.sync();
    }, attempt === 0 ? 0 : TouchVisualizerOverlay.OFFSET_MEASURE_RETRY_MS);
  }

  private static detach(): void {
    const content = TouchVisualizerOverlay.content;
    const uiContext = TouchVisualizerOverlay.boundContext;
    TouchVisualizerOverlay.content = null;
    TouchVisualizerOverlay.boundContext = null;
    TouchVisualizerOverlay.boundWindow = null;
    TouchVisualizerOverlay.visible = false;
    // 换窗口/UIContext 后偏移可能变（分屏、旋转、宿主切沉浸式），量到的值作废。
    TouchVisualizerOverlay.measuredOffsetY = null;
    TouchVisualizerOverlay.measuredOffsetX = null;
    if (content && uiContext) {
      try {
        uiContext.getOverlayManager().removeComponentContent(content);
        content.dispose();
      } catch (_) {
        // 窗口已经销毁（返回键 / 页面切换）就没什么可做的
      }
    }
  }

  private static resolveWindow(): window.Window | null {
    const provider = TouchVisualizerOverlay.windowProvider;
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
      // 页面还没 loadContent 完就没有 UIContext——这一拍不画，下一个触点再试。
      return null;
    }
  }

  /**
   * 浮层内容区顶边相对屏幕原点的距离（vp）。
   *
   * 就是状态栏那条 avoid area。量出来而不是写死：不同机型/刘海/分屏都不一样，
   * 写死一个数在别的设备上照样画错位置，而画错位置比不画更误导。
   */
  private static topInsetVp(win: window.Window, uiContext: UIContext): number {
    try {
      const area = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      return uiContext.px2vp(area.topRect.height);
    } catch (_) {
      return 0;
    }
  }
}
