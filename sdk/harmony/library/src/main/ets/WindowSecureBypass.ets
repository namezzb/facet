import { window } from '@kit.ArkUI';

const RECONCILE_INTERVAL_MS = 100;

type WindowProvider = () => window.Window | null;
type AsyncOperation = () => Promise<void>;

/**
 * HarmonyOS window-level screen-capture protection bypass.
 *
 * Mirrors Android/iOS connection-bound semantics: the process-local requested value defaults to
 * true, but the bypass is effective only while at least one authenticated Facet control channel
 * is alive. HarmonyOS has no pre-draw callback for Window privacy changes, so a serialized short
 * poll keeps clearing privacy mode when business code enables it again after page transitions.
 */
export class WindowSecureBypass {
  private static windowProvider: WindowProvider | null = null;
  private static requested: boolean = true;
  private static effective: boolean = false;
  private static connectedSources: Set<string> = new Set();
  private static applicationActive: boolean = true;
  private static observedWindow: window.Window | null = null;
  private static clearedObservedWindow: boolean = false;
  private static timerId: number = -1;
  private static generation: number = 0;
  private static operationTail: Promise<void> = Promise.resolve();

  static configure(windowProvider: WindowProvider): void {
    WindowSecureBypass.windowProvider = windowProvider;
    WindowSecureBypass.windowChanged();
  }

  static enabled(): boolean {
    return WindowSecureBypass.effective;
  }

  static setEnabled(enabled: boolean): void {
    WindowSecureBypass.requested = enabled;
    WindowSecureBypass.updateEffective();
  }

  static reportConnection(source: string, connected: boolean): void {
    if (source.length === 0) return;
    if (connected) {
      WindowSecureBypass.connectedSources.add(source);
    } else {
      WindowSecureBypass.connectedSources.delete(source);
    }
    WindowSecureBypass.updateEffective();
  }

  private static updateEffective(): void {
    const next = WindowSecureBypass.requested && WindowSecureBypass.connectedSources.size > 0;
    if (WindowSecureBypass.effective === next) return;
    WindowSecureBypass.effective = next;
    WindowSecureBypass.generation += 1;
    WindowSecureBypass.clearTimer();
    WindowSecureBypass.enqueue(async (): Promise<void> => {
      if (WindowSecureBypass.effective && WindowSecureBypass.applicationActive) {
        await WindowSecureBypass.reconcile();
      } else {
        await WindowSecureBypass.detachAndRestore();
      }
    });
  }

  static setApplicationActive(active: boolean): void {
    if (WindowSecureBypass.applicationActive === active) return;
    WindowSecureBypass.applicationActive = active;
    WindowSecureBypass.generation += 1;
    WindowSecureBypass.clearTimer();
    WindowSecureBypass.enqueue(async (): Promise<void> => {
      if (WindowSecureBypass.effective && WindowSecureBypass.applicationActive) {
        await WindowSecureBypass.reconcile();
      } else {
        await WindowSecureBypass.detachAndRestore();
      }
    });
  }

  static windowChanged(): void {
    WindowSecureBypass.generation += 1;
    WindowSecureBypass.clearTimer();
    WindowSecureBypass.enqueue(async (): Promise<void> => {
      await WindowSecureBypass.detachAndRestore();
      if (WindowSecureBypass.effective && WindowSecureBypass.applicationActive) {
        await WindowSecureBypass.reconcile();
      }
    });
  }

  private static async reconcile(): Promise<void> {
    if (!WindowSecureBypass.effective || !WindowSecureBypass.applicationActive) return;
    const target = WindowSecureBypass.windowProvider?.() ?? null;
    // setWindowStage() calls windowChanged() when the main window becomes available. Do not spin
    // forever when an integrating App has not bound a WindowStage yet.
    if (!target) return;

    if (WindowSecureBypass.observedWindow !== target) {
      await WindowSecureBypass.detachAndRestore();
      if (!WindowSecureBypass.effective || !WindowSecureBypass.applicationActive) return;
      WindowSecureBypass.observedWindow = target;
    }

    const generation = WindowSecureBypass.generation;
    try {
      if (target.getWindowProperties().isPrivacyMode === true) {
        await target.setWindowPrivacyMode(false);
        if (generation !== WindowSecureBypass.generation
          || !WindowSecureBypass.effective
          || !WindowSecureBypass.applicationActive
          || WindowSecureBypass.observedWindow !== target) {
          await WindowSecureBypass.restore(target);
          return;
        }
        WindowSecureBypass.clearedObservedWindow = true;
      }
    } catch (e) {
      console.warn('[FacetSDK] windowSecureBypass clear failed: ' + ((e as Error).message ?? String(e)));
    }
    WindowSecureBypass.scheduleNext();
  }

  private static scheduleNext(): void {
    WindowSecureBypass.clearTimer();
    if (!WindowSecureBypass.effective || !WindowSecureBypass.applicationActive) return;
    WindowSecureBypass.timerId = setTimeout(() => {
      WindowSecureBypass.timerId = -1;
      WindowSecureBypass.enqueue(() => WindowSecureBypass.reconcile());
    }, RECONCILE_INTERVAL_MS);
  }

  private static clearTimer(): void {
    if (WindowSecureBypass.timerId < 0) return;
    clearTimeout(WindowSecureBypass.timerId);
    WindowSecureBypass.timerId = -1;
  }

  private static async detachAndRestore(): Promise<void> {
    const target = WindowSecureBypass.observedWindow;
    const shouldRestore = WindowSecureBypass.clearedObservedWindow;
    WindowSecureBypass.observedWindow = null;
    WindowSecureBypass.clearedObservedWindow = false;
    if (target && shouldRestore) await WindowSecureBypass.restore(target);
  }

  private static async restore(target: window.Window): Promise<void> {
    try {
      if (target.getWindowProperties().isPrivacyMode === false) {
        await target.setWindowPrivacyMode(true);
      }
    } catch (e) {
      console.warn('[FacetSDK] windowSecureBypass restore failed: ' + ((e as Error).message ?? String(e)));
    }
  }

  private static enqueue(operation: AsyncOperation): void {
    const next = WindowSecureBypass.operationTail.then(operation, operation);
    WindowSecureBypass.operationTail = next.then((): void => {}, (): void => {});
  }
}
