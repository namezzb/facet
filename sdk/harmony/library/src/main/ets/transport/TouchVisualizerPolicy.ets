/**
 * 触点可视化的**默认模式**。
 *
 * 设备端绘制是 opt-in：配置缺 `mode` 时必须落在 Web-only，否则一份残缺配置就能把 overlay
 * 意外画到用户的真机屏幕上。
 *
 * ⚠️ 这个值与 `packages/server/src/touch-visualizer/defaults.ts` 的 `DEFAULT_PRESET`
 * （`configForDeviceOverlay(false)` → `mode: 'off'`）必须一致。三端 SDK 各有一份同名常量
 * （iOS `TouchVisualizerPolicy.swift`、Android `TouchVisualizerPolicy.kt`）——
 * 跨语言无法共享代码，所以靠「每端只有一处字面量 + 各自单测钉住」来防漂移。
 * 改默认值时四处一起改，漏一处就会出现「未推配置的窗口期」与「已推配置」行为分叉。
 */
export const TOUCH_VISUALIZER_DEFAULT_MODE: string = 'off';

/** 设备端绘制模式名。只有它才允许在设备屏幕上画。 */
export const TOUCH_VISUALIZER_DEVICE_OVERLAY_MODE: string = 'sdk-overlay';

/** 一个 source（agent / user / device）的显示配置。 */
export interface TouchVisualizerSourceConfig {
  show?: boolean;
  color?: string;
}

/**
 * SDK 侧持有的触点配置。
 *
 * **只存内存**（模块级单例，不落 preferences）：App 冷启即回到默认的 off，
 * 也就是「设备端不画」。要出现设备端触点，必须由 core server 显式下发 `sdk-overlay`。
 */
export class TouchVisualizerState {
  private static enabled: boolean = true;
  private static mode: string = TOUCH_VISUALIZER_DEFAULT_MODE;
  private static sources: Record<string, TouchVisualizerSourceConfig> = {};
  private static opacity: number = 0.7;

  static apply(config: Record<string, Object>): void {
    TouchVisualizerState.enabled = (config['enabled'] as boolean) ?? true;
    TouchVisualizerState.mode = (config['mode'] as string) ?? TOUCH_VISUALIZER_DEFAULT_MODE;
    const sources = config['sources'] as Record<string, Object> | undefined;
    const next: Record<string, TouchVisualizerSourceConfig> = {};
    if (sources) {
      for (const key of Object.keys(sources)) {
        const entry = sources[key] as Record<string, Object> | undefined;
        if (!entry) continue;
        next[key] = {
          show: entry['show'] as boolean | undefined,
          color: entry['color'] as string | undefined,
        };
      }
    }
    TouchVisualizerState.sources = next;
    const appearance = config['appearance'] as Record<string, Object> | undefined;
    const opacity = appearance?.['opacity'] as number | undefined;
    TouchVisualizerState.opacity = (opacity !== undefined && opacity >= 0 && opacity <= 1) ? opacity : 0.7;
  }

  static currentEnabled(): boolean {
    return TouchVisualizerState.enabled;
  }

  static currentMode(): string {
    return TouchVisualizerState.mode;
  }

  static currentOpacity(): number {
    return TouchVisualizerState.opacity;
  }

  /** 这份配置是否要求**设备端**绘制。 */
  static usesDeviceOverlay(): boolean {
    return TouchVisualizerState.enabled
      && TouchVisualizerState.mode === TOUCH_VISUALIZER_DEVICE_OVERLAY_MODE;
  }

  /**
   * 该 source 的触点该不该画。
   *
   * source 缺配置时按**画**处理（fail-open，与 iOS/Android 一致）：既然调用方已经显式
   * 开了 sdk-overlay，漏配某个 source 更可能是配置不全而不是「就是要藏这一类」。
   */
  static canDraw(source: string): boolean {
    if (!TouchVisualizerState.usesDeviceOverlay()) return false;
    const entry = TouchVisualizerState.sources[source];
    if (!entry) return true;
    return entry.show ?? true;
  }

  static colorFor(source: string): string {
    const entry = TouchVisualizerState.sources[source];
    const color = entry?.color;
    if (color !== undefined && color.length > 0) return color;
    const agent = TouchVisualizerState.sources['agent']?.color;
    if (agent !== undefined && agent.length > 0) return agent;
    return '#3B82F6';
  }

  /** 测试用：复位到内建缺省。 */
  static resetForTesting(): void {
    TouchVisualizerState.enabled = true;
    TouchVisualizerState.mode = TOUCH_VISUALIZER_DEFAULT_MODE;
    TouchVisualizerState.sources = {};
    TouchVisualizerState.opacity = 0.7;
  }
}
