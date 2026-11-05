import display from '@ohos.display';
import window from '@ohos.window';

import { Facet } from '../Facet';
import { EventStore, Params } from '../EventStore';
import { InputCommandResult, WindowFrameSample } from '../transport/MessageTypes';

/**
 * 窗口几何（planning/205）。
 *
 * HarmonyOS 与另外两端都不同：`aa` 与 `hidumper` 都没有窗口写能力（`aa start --wl/--wt/
 * --ww/--wh` 只能在冷启动时定位，改不了运行中的窗口），所以只能由 app 自己调
 * `@ohos.window`。SDK 已经持有主窗口（`Facet.getMainWindow()`），基础设施到位。
 *
 * 三条路：`fullscreen` → `maximize()`；其余 preset → **先 `recover()` 进浮窗**再
 * move + resize；显式 rect → 同样先 recover 再摆。
 *
 * 为什么必须先 recover（2026-08-03 XYAO-W00 真机实测得出）：主窗口在全屏态下 `resize`
 * **恒失败**（`Window resize failed` / 1300002 window state abnormal），8 个 preset 无一
 * 例外、窗口一次都没动过。初版靠 `setWindowMode(FLOATING)` 完成这一步，而
 * `window.WindowMode` / `Window.setWindowMode` 是 HarmonyOS 旧版独有，当前工具链
 * （API 20 / 6.0.0，OpenHarmony 13 与 20 同样）里都不存在——那次移除把「让窗口变得可调整」
 * 这个**硬前置**整个抹掉了，于是 move+resize 永远打在一个不可调整的窗口上。
 * `recover()` 的文档原文「Restores the main window from the full-screen, maximized, or
 * split-screen mode to a floating window」正是它的现代等价物。
 * （205 的验证矩阵里 HarmonyOS 一直是 ⏸，这段代码从落地起没在真机上编译过，更没跑过。）
 *
 * **2026-08-04 真机结论：这条路在 HarmonyOS NEXT 平板上一档都走不通。**
 * XYAO-W00 上 8 个 preset 逐个点完，窗口 rect 一次没变过——`recover()` 切不出全屏
 * （`hidumper` 里恒 `Mode=1`），`resize()` 随即抛 1300002；清单补 `supportWindowMode`
 * （`bm dump` 确认已进包 `[0,1,2]`）也没用。`fullscreen` 走 `maximize()` 同样没有可观测
 * 效果：窗口本来就是全屏，`maximize` 前后 `Mode`、状态栏、导航栏全无变化。
 *
 * 所以 `input-router` 已把 harmonyos 列为**平台级不支持**，正常链路上这个 handler 收不到
 * 命令；保留它是因为 demo 的调试页会直接调（`pages/WindowDebug.ets`），换到允许自由窗口
 * 的形态（如 PC）上还能重新验证。**别把它当成可用能力去接线。**
 *
 * 代价另记：left-half / right-half 即便将来能跑，也是几何模拟，拿不到系统吸附的分屏联动
 * 与模式记忆，结果里带 warning 如实说明。
 */

interface TargetRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

interface ScreenSize {
  width: number;
  height: number;
}

export class WindowGeometryHandler {

  private static readonly BACKEND: string = 'harmony-windowClass';

  /** 窗口化后高度取可用高度的比例，与 iOS/Android 侧口径一致。 */
  private static readonly WINDOWED_HEIGHT_RATIO: number = 0.9;

  /**
   * 达成判定的容差（px）。系统会为安全区/圆角/最小尺寸做几个像素的微调，那是正常的；
   * 但「完全没动」的偏差是几百上千像素，任何合理容差都能抓住。取小值以免放过真失败。
   */
  private static readonly GEOMETRY_TOLERANCE_PX: number = 8;

  /** recover 后等窗口态落定：最多 ~600ms，够系统走完一次布局，又不至于让调用方感到卡。 */
  private static readonly RECOVER_POLL_TIMES: number = 6;
  private static readonly RECOVER_POLL_INTERVAL_MS: number = 100;

  static async execute(command: Record<string, Object>): Promise<InputCommandResult> {
    const win = Facet.getMainWindow();
    if (!win) {
      EventStore.shared().record('facet.window.geometry.unavailable', Params.of('reason', 'no-main-window'));
      const fail: InputCommandResult = { success: false, backend: WindowGeometryHandler.BACKEND };
      return fail;
    }

    const preset = command['preset'] as string | undefined;
    const rect = command['rect'] as Record<string, Object> | undefined;
    const warnings: string[] = [];
    /** 这次真正请求的几何，留到最后与实际达成对账。 */
    let requested: TargetRect | null = null;

    try {
      if (preset === 'fullscreen') {
        // 全屏走 `maximize()`，不要自己 move 到 (0,0) 再 resize 成屏幕尺寸：后者在真机上
        // 直接被 WindowManager 拒（1300002 window state abnormal），而且就算成功也拿不到
        // 沉浸式布局。`maximize` 默认 ENTER_IMMERSIVE，正是这一档想要的。
        await win.maximize();
      } else if (preset) {
        // **先 recover 再调几何**——这是 2026-08-03 真机实测得出的硬前置：主窗口处于全屏态时
        // `resize` 恒抛 `Window resize failed`（1300002 window state abnormal），8 个 preset
        // 无一例外。`recover()` 的文档原文是「Restores the main window from the full-screen,
        // maximized, or split-screen mode to a floating window」，正是初版 `setWindowMode
        // (FLOATING)` 的现代等价物——那个 API 被 SDK 移除后，这一步一度整个丢失，于是
        // move+resize 永远打在一个不可调整的窗口上。
        //
        // 已经是浮窗时 recover 会抛 1300001 Repeated operation，那是良性的，吞掉即可——
        // 目的已经达成。别让它冒充几何失败。
        await WindowGeometryHandler.enterFloating(win, warnings);
        const target = WindowGeometryHandler.presetRect(preset);
        if (!target) {
          // 拿不到屏幕尺寸就什么都做不了。初版在这里是静默跳过——那时还有 setWindowMode
          // 兜底，现在没有了，静默跳过等于「报成功但窗口没动」。如实失败。
          EventStore.shared().record('facet.window.geometry.unavailable',
            Params.of('reason', 'no-display-size').and('preset', preset));
          const fail: InputCommandResult = { success: false, backend: WindowGeometryHandler.BACKEND };
          return fail;
        }
        requested = target;
        await win.moveWindowTo(target.x, target.y);
        await win.resize(Math.max(1, target.width), Math.max(1, target.height));
        if (WindowGeometryHandler.isSystemSnapPreset(preset)) {
          warnings.push(
            `${preset} is emulated by move+resize; window.setWindowMode is unavailable on this SDK, so system snapping behaviour (split pairing, mode memory) does not apply`);
        }
      } else if (rect) {
        // 显式 rect 撞的是同一堵墙——全屏态下 resize 一样失败，所以同样要先 recover。
        await WindowGeometryHandler.enterFloating(win, warnings);
        const asked: TargetRect = {
          x: Number(rect['x'] ?? 0),
          y: Number(rect['y'] ?? 0),
          width: Math.max(1, Number(rect['width'] ?? 1)),
          height: Math.max(1, Number(rect['height'] ?? 1)),
        };
        requested = asked;
        // 顺序与 HighlightOverlay 已跑通的一致：先 move 再 resize。
        await win.moveWindowTo(asked.x, asked.y);
        await win.resize(asked.width, asked.height);
      } else {
        const fail: InputCommandResult = { success: false, backend: WindowGeometryHandler.BACKEND };
        return fail;
      }
    } catch (err) {
      // 系统可能拒绝（不支持该模式 / 尺寸越界），如实回报而不是假装成功。
      const message = err instanceof Error ? err.message : String(err);
      EventStore.shared().record('facet.window.geometry.failed', Params.of('error', message));
      // **原因必须回传给调用方**：只给 success:false 的话，「窗口没动」在对面看来
      // 与「设备不支持」「参数不合法」「系统拒绝」完全无法区分——2026-08-03 真机
      // 调试时就卡在这里，页面上只有 success=false，得改代码才能知道为什么。
      const fail: InputCommandResult = {
        success: false,
        backend: WindowGeometryHandler.BACKEND,
        warnings: [`window geometry failed: ${message}`],
      };
      return fail;
    }

    const achieved = WindowGeometryHandler.sampleFrame(win);

    // 达成校验。**「没抛异常」不等于「做到了」**：系统会静默钳制——不报错也不照做。
    // 2026-08-03 真机实测（XYAO-W00）：窗口处于自由窗口态时 move/resize 双双不抛异常，
    // 但窗口三个值一动不动，旧代码照样报 success=true。那比全报错更有害：调用方据此
    // 认为窗口已就位，后续按目标坐标做的一切（点击、截图比对）全部错位且无从察觉。
    // 全屏态下则是另一种表现——resize 直接抛 1300002 window state abnormal。
    if (requested && achieved) {
      const drift = Math.max(
        Math.abs(achieved.x - requested.x),
        Math.abs(achieved.y - requested.y),
        Math.abs(achieved.width - requested.width),
        Math.abs(achieved.height - requested.height),
      );
      if (drift > WindowGeometryHandler.GEOMETRY_TOLERANCE_PX) {
        EventStore.shared().record('facet.window.geometry.clamped',
          Params.of('preset', preset ?? 'rect').and('drift', `${drift}`));
        const clamped: InputCommandResult = {
          success: false,
          backend: WindowGeometryHandler.BACKEND,
          achievedFrame: achieved,
          warnings: warnings.concat([
            `window manager clamped the request: asked x=${requested.x} y=${requested.y} w=${requested.width} h=${requested.height}, got x=${achieved.x} y=${achieved.y} w=${achieved.width} h=${achieved.height} (drift ${drift}px)`,
          ]),
        };
        if (preset) clamped.achievedPreset = preset;
        return clamped;
      }
    }

    const result: InputCommandResult = {
      success: true,
      backend: WindowGeometryHandler.BACKEND,
      achievedFrame: achieved,
    };
    if (preset) result.achievedPreset = preset;
    if (rect && achieved) {
      result.deltaFromRequested = {
        dx: achieved.x - Number(rect['x'] ?? 0),
        dy: achieved.y - Number(rect['y'] ?? 0),
        dw: achieved.width - Number(rect['width'] ?? 0),
        dh: achieved.height - Number(rect['height'] ?? 0),
      };
    }
    if (warnings.length > 0) result.warnings = warnings;

    EventStore.shared().record('facet.window.geometry',
      Params.of('preset', preset ?? 'rect').and('backend', WindowGeometryHandler.BACKEND));
    return result;
  }

  /**
   * 让窗口进入可调整（浮窗）状态——`resize` 的硬前置。
   *
   * `recover()` 的 Promise resolve **不代表窗口态已经切完**：系统还要走一遍布局/动画。
   * 实测（2026-08-03 XYAO-W00）recover 不抛异常，但紧接着的 resize 仍报
   * `Window resize failed`，窗口 rect 一动不动——resolve 之后立刻量，量到的还是旧状态。
   * 所以这里 recover 完要等一拍，并**用实际 rect 变化来确认**，而不是信 Promise。
   *
   * 已经是浮窗时 recover 抛 1300001 Repeated operation，良性，吞掉即可。
   */
  private static async enterFloating(win: window.Window, warnings: string[]): Promise<void> {
    const before = WindowGeometryHandler.sampleFrame(win);
    try {
      await win.recover();
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      // 1300001 = Repeated operation：已经是浮窗，正是我们要的状态，不必报警。
      if (message.indexOf('1300001') < 0 && message.indexOf('Repeated') < 0) {
        warnings.push(`recover() before geometry: ${message}`);
      }
      return;
    }
    // 轮询等待窗口态真的变了。上限很短——这一步只是等系统落一次布局，
    // 等太久会把「设备不支持浮窗」拖成一次可感知的卡顿。
    for (let i = 0; i < WindowGeometryHandler.RECOVER_POLL_TIMES; i++) {
      await WindowGeometryHandler.sleep(WindowGeometryHandler.RECOVER_POLL_INTERVAL_MS);
      const now = WindowGeometryHandler.sampleFrame(win);
      if (!before || !now) return;
      if (now.width !== before.width || now.height !== before.height
        || now.x !== before.x || now.y !== before.y) {
        return;
      }
    }
    warnings.push('recover() returned but the window stayed in its current mode; this device does not let an app enter floating mode on its own, so resize will be rejected (1300002)');
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => { setTimeout(resolve, ms); });
  }

  /**
   * 左右半屏是几何模拟——结果里要如实带 warning。
   *
   * `fullscreen` 不在此列：它走 `maximize()`，那是真正的系统能力（含沉浸式布局），
   * 不是模拟。
   */
  private static isSystemSnapPreset(preset: string): boolean {
    return preset === 'left-half' || preset === 'right-half';
  }

  /**
   * 屏幕尺寸（px）。
   *
   * **必须问 display，不能拿 `windowRect` 当屏幕**——初版就是这么做的（变量名还叫
   * `display`、注释写"可用区域"），可窗口化时 `windowRect` 是窗口自己的矩形，于是
   * 「居中」是相对窗口自身居中，越算越偏。同一类错误在 Android 侧也犯过一次
   * （`computeDpToPxRatio` 拿窗口宽当屏幕宽，planning/208）。
   */
  private static screenSize(): ScreenSize | null {
    try {
      const info = display.getDefaultDisplaySync();
      if (!info || info.width <= 0 || info.height <= 0) return null;
      const size: ScreenSize = { width: info.width, height: info.height };
      return size;
    } catch (_) {
      return null;
    }
  }

  /**
   * preset → 目标 rect（px）。拿不到屏幕尺寸返回 null，由调用方如实报失败——
   * 不猜尺寸，免得把窗口摆到看不见的地方。
   */
  private static presetRect(preset: string): TargetRect | null {
    const screen = WindowGeometryHandler.screenSize();
    if (!screen) return null;
    const screenWidth = screen.width;
    const screenHeight = screen.height;

    if (preset === 'fullscreen') {
      const full: TargetRect = { x: 0, y: 0, width: screenWidth, height: screenHeight };
      return full;
    }
    // 左右半屏按整数半宽切，右半用 `screenWidth - half` 而不是再算一次 round，
    // 否则奇数宽度下两半之间会留一条缝。
    const half = Math.round(screenWidth / 2);
    if (preset === 'left-half') {
      const left: TargetRect = { x: 0, y: 0, width: half, height: screenHeight };
      return left;
    }
    if (preset === 'right-half') {
      const right: TargetRect = {
        x: half, y: 0, width: screenWidth - half, height: screenHeight,
      };
      return right;
    }

    // windowed / center / 三个宽度档：居中的浮窗。
    const desiredWidth = WindowGeometryHandler.presetWidth(preset, screenWidth);
    const width = Math.min(desiredWidth, screenWidth);
    const height = Math.round(screenHeight * WindowGeometryHandler.WINDOWED_HEIGHT_RATIO);
    const centered: TargetRect = {
      x: Math.round((screenWidth - width) / 2),
      y: Math.round((screenHeight - height) / 2),
      width: width,
      height: height,
    };
    return centered;
  }

  private static presetWidth(preset: string, screenWidth: number): number {
    if (preset === 'compact') return 400;
    if (preset === 'medium') return 640;
    if (preset === 'regular') return 900;
    return Math.round(screenWidth * 0.6);
  }

  private static sampleFrame(win: window.Window): WindowFrameSample | undefined {
    try {
      const rect = win.getWindowProperties().windowRect;
      if (!rect) return undefined;
      const sample: WindowFrameSample = {
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height,
        source: 'harmony-window-getRect',
        sampledAtMs: Date.now(),
      };
      return sample;
    } catch (_) {
      return undefined;
    }
  }
}
