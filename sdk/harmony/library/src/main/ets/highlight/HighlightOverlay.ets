import { UIContext, ComponentContent, window } from '@kit.ArkUI';
import { RectPayload } from '../transport/MessageTypes';

/** 一个仍然活着的高亮框。`id` 兼作 ForEach 的 key，取的就是节点 oid。 */
interface HighlightBoxSpec {
  id: number;
  x: number;
  y: number;
  width: number;
  height: number;
  color: string;
}

/** 全局 @Builder 只能收一个参数，所以打成一个 interface（与触点层同）。 */
interface HighlightBoxesParams {
  boxes: HighlightBoxSpec[];
  /** 浮层内容区相对屏幕原点的偏移（vp），见 HighlightOverlay.topInsetVp。 */
  offsetY: number;
}

/**
 * 高亮层：铺满窗口的透明 Stack，里面按绝对坐标摆矩形框。
 *
 * `hitTestBehavior(Transparent)` 是**功能要求不是美观要求**：选中一个节点之后如果
 * 点不动界面了，那不是"高亮"，是"卡住"。
 */
@Builder
function highlightBoxesLayer(params: HighlightBoxesParams) {
  Stack() {
    ForEach(params.boxes, (box: HighlightBoxSpec) => {
      Column()
        .width(box.width)
        .height(box.height)
        .backgroundColor(HighlightOverlay.fillOf(box.color))
        .border({ width: 2, color: box.color, radius: 4 })
        .position({ x: box.x, y: box.y - params.offsetY })
    }, (box: HighlightBoxSpec) => `${box.id}`)
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent)
}

/**
 * HarmonyOS 的节点高亮（`selectView` / `hitTestAndHighlightAtPoint`）。
 *
 * ## 载体为什么不是 `window.createWindow(TYPE_FLOAT)`
 *
 * 初版是 TYPE_FLOAT 子窗，**在真机上一个像素都没画出来过**，而且比触点那次更隐蔽 ——
 * 触点至少还有一句 `console.error`，这里连 `.catch(() => {})` 都是空的，
 * 于是 `selectView` 一直老实回 `ok: true`。
 *
 * `TYPE_FLOAT` 是系统级悬浮窗，要 `ohos.permission.SYSTEM_FLOAT_WINDOW`
 * （system_basic 等级，普通应用签不到）。SDK 与 demo 都只声明了 INTERNET，
 * 每一次 `createWindow` 都被系统拒掉（真机原文：
 * `This window state is abnormal.Create window failed`）。
 *
 * 换成 `UIContext.getOverlayManager()` —— 与 `TouchVisualizerOverlay` 同一条通道，
 * 不要权限、坐标系就是窗口内容区、随窗口生命周期回收。**结论是实测的**：
 * 2026-08-16 在 ALN-AL00 上对同一个节点选中前后各取一张截图，矩形内 165451 个像素
 * 的平均 RGB 一模一样（ΔRGB = 0.00/0.00/0.00），而同一套取证对一次真实 tap 能立刻测出变化。
 *
 * ## 一条更早的岔路
 *
 * 这条路上还叠着一个**路由**缺陷：core 的 `select-view` 当时把请求发给设备面 facade，
 * 鸿蒙上直接 502 `Method selectView not supported in hdc-uitest mode` ——
 * 请求根本到不了 SDK。修在 `server/src/device/view-routes.ts`（与 popup shield 同一条判据）。
 * 两个缺陷叠在一起，任何一个单独修都看不到高亮。
 */
export class HighlightOverlay {
  /**
   * 宿主注入「去哪儿画」。
   *
   * 不直接 `import { Facet }`：`Facet` → `WebSocketServer` → `RequestHandler` →
   * 本模块，再反向 import 就成环，而 ArkTS 上这个环真机会打崩冷启动
   * （见 ConnectionToast 与 TouchVisualizerOverlay 的注释）。
   */
  private static windowProvider: (() => window.Window | null) | null = null;

  private static boxes: HighlightBoxSpec[] = [];
  private static timers: Map<number, number> = new Map();

  private static content: ComponentContent<HighlightBoxesParams> | null = null;
  /** content 绑死在创建它的那个 UIContext 上；窗口换了必须整层重建。 */
  private static boundContext: UIContext | null = null;
  /** 上一次绘制失败的原因（没有失败则为 null）。 */
  private static lastError: string | null = null;

  static configure(windowProvider: () => window.Window | null): void {
    HighlightOverlay.windowProvider = windowProvider;
  }

  static show(frame: RectPayload, oid: number,
    colorHex: string = '#5B8CFF', durationMs: number = 900): void {
    HighlightOverlay.removeBox(oid, false);

    const box: HighlightBoxSpec = {
      id: oid,
      x: frame.x,
      y: frame.y,
      width: Math.max(1, frame.width),
      height: Math.max(1, frame.height),
      color: colorHex,
    };
    HighlightOverlay.boxes.push(box);
    const timerId = setTimeout(() => {
      HighlightOverlay.removeBox(oid, true);
    }, durationMs);
    HighlightOverlay.timers.set(oid, timerId);
    HighlightOverlay.sync();
  }

  static clear(oid?: number): void {
    if (oid !== undefined) {
      HighlightOverlay.removeBox(oid, true);
      return;
    }
    HighlightOverlay.timers.forEach((timerId: number) => {
      clearTimeout(timerId);
    });
    HighlightOverlay.timers.clear();
    HighlightOverlay.boxes = [];
    HighlightOverlay.sync();
  }

  /** 排障用：上一次绘制失败的原因（没有失败则为 null）。 */
  static getLastError(): string | null {
    return HighlightOverlay.lastError;
  }

  /** 描边色 + 16% 填充。与 Web 侧选中框的观感一致。 */
  static fillOf(colorHex: string): string {
    const clean = colorHex.replace('#', '');
    if (clean.length < 6) return '#295B8CFF';
    return `#29${clean.substring(0, 6)}`;
  }

  private static removeBox(oid: number, resync: boolean): void {
    const timerId = HighlightOverlay.timers.get(oid);
    if (timerId !== undefined) {
      clearTimeout(timerId);
      HighlightOverlay.timers.delete(oid);
    }
    const next: HighlightBoxSpec[] = [];
    for (const box of HighlightOverlay.boxes) {
      if (box.id !== oid) next.push(box);
    }
    HighlightOverlay.boxes = next;
    if (resync) HighlightOverlay.sync();
  }

  /**
   * 把当前 boxes 推到浮层：没有框就摘掉整层，有框就建/更新。
   *
   * 空了要真的摘掉，而不是留一个空 Stack —— 铺满窗口的常驻节点即便透明也会进
   * 每一帧的布局与命中测试。
   */
  private static sync(): void {
    if (HighlightOverlay.boxes.length === 0) {
      HighlightOverlay.detach();
      return;
    }
    const win = HighlightOverlay.resolveWindow();
    const uiContext = win ? HighlightOverlay.uiContextOf(win) : null;
    if (!win || !uiContext) {
      HighlightOverlay.lastError = 'no UIContext (window not ready or app in background)';
      return;
    }
    if (HighlightOverlay.boundContext !== null
      && HighlightOverlay.boundContext !== uiContext) {
      HighlightOverlay.detach();
    }

    const params: HighlightBoxesParams = {
      boxes: HighlightOverlay.boxes,
      offsetY: HighlightOverlay.topInsetVp(win, uiContext),
    };
    try {
      const existing = HighlightOverlay.content;
      if (existing) {
        existing.update(params);
      } else {
        const content: ComponentContent<HighlightBoxesParams> =
          new ComponentContent(uiContext, wrapBuilder(highlightBoxesLayer), params);
        uiContext.getOverlayManager().addComponentContent(content);
        HighlightOverlay.content = content;
        HighlightOverlay.boundContext = uiContext;
      }
      HighlightOverlay.lastError = null;
    } catch (e) {
      HighlightOverlay.lastError = `overlay add failed: ${e}`;
      console.error(`[facet] highlight overlay add failed: ${e}`);
    }
  }

  private static detach(): void {
    const content = HighlightOverlay.content;
    const uiContext = HighlightOverlay.boundContext;
    HighlightOverlay.content = null;
    HighlightOverlay.boundContext = null;
    if (!content || !uiContext) return;
    try {
      uiContext.getOverlayManager().removeComponentContent(content);
      content.dispose();
    } catch (_) {
      // 窗口已经销毁（返回键 / 页面切换）就没什么可做的
    }
  }

  private static resolveWindow(): window.Window | null {
    const provider = HighlightOverlay.windowProvider;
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
      // 页面还没 loadContent 完就没有 UIContext——这一拍不画。
      return null;
    }
  }

  /**
   * 浮层内容区顶边相对屏幕原点的距离（vp）。
   *
   * 就是状态栏那条 avoid area。量出来而不是写死：不同机型/刘海/分屏都不一样，
   * 而高亮画错位置比不画更误导 —— 它是"就是这个节点"的断言。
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
