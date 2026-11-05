import { EventStore, Params } from '../EventStore';
import { TouchVisualizerOverlay } from '../highlight/TouchVisualizerOverlay';
import { TouchVisualizerState } from './TouchVisualizerPolicy';

/**
 * 流式触点上一次的成败，用来给 `touchMoved` 的面包屑去重。
 *
 * 一次拖动是几十条 `moved`（实测 118Hz），每条记一次 `drew` 会在一分多钟内把 5000 条
 * 的环形缓冲整个挤空 —— 连 `facet.sdk.started` 都会消失，排查就没有锚点了。
 * 而连续成功的 `moved` 里，第 2 条之后没有任何新信息：真正值得留痕的是**成败翻转**。
 */
let lastStreamOutcome: string | null = null;

/**
 * 设备端触点绘制（仅 `mode === 'sdk-overlay'` 且该 source 允许时）。
 *
 * 画在**注入之后**：注入失败也照画是有意的——用户要看的是「agent 往哪儿点了」，
 * 那恰恰是排查「点了没反应」的关键线索；只在 canDraw 关时才完全不画。
 *
 * **为什么单独成一个模块**：这段逻辑原先是 `RequestHandler` 的私有静态方法，而
 * `inputCommand` 在 `WebSocketServer` 里被无条件路由给 `AsyncRequestHandler`
 * （`RequestHandler.dispatch` 之前就 return 了）——于是绘制挂在一条永远走不到的分支上，
 * 表现是「配置到了 SDK（getEvents 有 touchVisualizer.updated）但一次都没画」。
 * 摆到公共模块、由真正处理注入的那一侧调用，才不会再有人改错地方。
 *
 * **返回值 = 这一笔到底画上去了没有**，不是「配置允许画」。`DeviceTouchEmitter` 拿它
 * 当 `DeviceTouchEvent.drawn` 上报，而 server 靠 `drawn` 决定要不要再推给 Web
 * （画过就不推，免得重影）。所以「想画但没画成」——拿不到 UIContext（App 在后台、
 * 窗口还没 loadContent 完）、`addComponentContent` 失败——必须返回 false，
 * 否则这一笔设备端没画、Web 也不画，**两边都没有、静默消失**
 * （protocol 的 `DeviceTouchEvent.drawn` 注释点名担心的正是这个盲区）。
 */
export function drawTouchVisualizer(kind: string, command: Record<string, Object>,
  source: string): boolean {
  if (!TouchVisualizerState.canDraw(source)) {
    return false;
  }
  const color = TouchVisualizerState.colorFor(source);
  const opacity = TouchVisualizerState.currentOpacity();
  const x = Number(command['x'] ?? 0);
  const y = Number(command['y'] ?? 0);
  if (kind === 'tap' || kind === 'doubleTap' || kind === 'longPress') {
    // 离散命令画单点（与 Web 的 ripple 对应）：点一下没有起止之分。
    TouchVisualizerOverlay.showDot(x, y, color, opacity);
  } else if (kind === 'touchBegan') {
    // **起点空心**（与 Web `.swipeTrailOrigin { fill: none }` 对齐）：一眼看出手势从哪儿起。
    TouchVisualizerOverlay.showOriginDot(x, y, color, opacity);
  } else if (kind === 'touchMoved') {
    // 途经点用小点串成轨迹。Web 那边是一条折线，鸿蒙这层的折线渲染还没搞定
    // （见 TouchVisualizerOverlay 里 builder 的注释），所以先做到形状对齐。
    TouchVisualizerOverlay.showTrailDot(x, y, color, opacity);
  } else if (kind === 'touchEnded') {
    // **终点实心**（与 Web `.swipeTrailHead { fill }` 对齐）。
    TouchVisualizerOverlay.showDot(x, y, color, opacity);
  } else if (kind === 'swipe') {
    const fromX = Number(command['fromX'] ?? 0);
    const fromY = Number(command['fromY'] ?? 0);
    const toX = Number(command['toX'] ?? fromX);
    const toY = Number(command['toY'] ?? fromY);
    // 沿途落几个小点表达方向，终点用头点——鸿蒙这层画的是点不是折线，见
    // TouchVisualizerOverlay 的注释。
    // agent 的 swipe：起点空心、沿途小点、终点实心 —— 与流式那条同一套形状。
    TouchVisualizerOverlay.showOriginDot(fromX, fromY, color, opacity);
    const steps = 4;
    for (let i = 1; i < steps; i++) {
      const t = i / steps;
      TouchVisualizerOverlay.showTrailDot(
        fromX + (toX - fromX) * t, fromY + (toY - fromY) * t, color, opacity);
    }
    TouchVisualizerOverlay.showDot(toX, toY, color, opacity);
  } else {
    return false;
  }

  /**
   * 留痕**在绘制之后**，并且把失败原因一起带上。
   *
   * 原先只在绘制前记一条 `drew`，于是「函数跑到了」被当成「屏幕上出现了」——
   * 2026-08-16 真机上 `drew` 每次都有，像素一个都没有，卡在
   * `createWindow(TYPE_FLOAT)` 的权限拒绝上，而那条失败只走 console，
   * CLI 完全看不见（见 TouchVisualizerOverlay 的注释）。现在成败都进 EventStore。
   *
   * 顺带更正一条早先写在这里的错误结论：鸿蒙 ArkTS 的 `console.error`
   * **是进 hilog 的**（域 A03D00、tag `JSAPP`，`hdc shell hilog` 能看到）。
   * 当初没查到只是过滤方式不对。EventStore 仍然是首选通道 —— 它跟着 getEvents
   * 走回 CLI，不用连着设备捞日志。
   */
  const error = TouchVisualizerOverlay.getLastError();
  const ok = error === null;
  if (kind === 'touchMoved') {
    // 流式：只在成败翻转时留一条（见 lastStreamOutcome 的注释）。
    const outcome = ok ? 'ok' : `fail:${error}`;
    if (outcome !== lastStreamOutcome) {
      lastStreamOutcome = outcome;
      EventStore.shared().record('facet.touchVisualizer.drew',
        Params.of('kind', kind).and('source', source).and('ok', ok)
          .and('error', error ?? '').and('note', 'stream outcome changed'));
    }
  } else {
    lastStreamOutcome = null;
    EventStore.shared().record('facet.touchVisualizer.drew',
      Params.of('kind', kind).and('source', source).and('ok', ok)
        .and('error', error ?? ''));
  }
  return ok;
}
