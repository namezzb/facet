import { UIContext, UIObserver, uiObserver, window } from '@kit.ArkUI';
import { EventStore, Params } from './EventStore';

class ViewChangeEventData {
  seq: number;
  reason: string;

  constructor(seq: number, reason: string) {
    this.seq = seq;
    this.reason = reason;
  }
}

/**
 * ArkUI 内容变化提示。只监听布局与页面/窗口状态，不监听 willDraw：视频与动画逐帧绘制
 * 不代表语义树逐帧变化。服务端仍以 selector 求值为准，信号缺席时由自校准退回轮询。
 */
export class ViewTreeChangeEmitter {
  static readonly EVENT_NAME: string = 'viewTreeChanged';
  private static readonly THROTTLE_MS: number = 100;
  private static readonly CONTEXT_RETRY_MS: number = 100;
  private static readonly CONTEXT_RETRY_MAX: number = 50;

  private static eventSender: ((eventName: string, data: Object) => void) | null = null;
  private static boundWindow: window.Window | null = null;
  private static context: UIContext | null = null;
  private static observer: UIObserver | null = null;
  private static seq: number = 0;
  private static lastEmitAt: number = 0;
  private static trailingTimer: number = -1;
  private static contextRetryTimer: number = -1;
  private static contextRetries: number = 0;

  private static readonly layoutCallback: () => void = () => ViewTreeChangeEmitter.noteChange('layout');
  private static readonly navCallback: (info: uiObserver.NavDestinationInfo) => void =
    (_info: uiObserver.NavDestinationInfo) => ViewTreeChangeEmitter.noteChange('navigation');
  private static readonly routerCallback: (info: uiObserver.RouterPageInfo) => void =
    (_info: uiObserver.RouterPageInfo) => ViewTreeChangeEmitter.noteChange('router');
  private static readonly windowCallback: (event: window.WindowEventType) => void =
    (event: window.WindowEventType) => {
      if (event === window.WindowEventType.WINDOW_DESTROYED) {
        ViewTreeChangeEmitter.noteChange('window');
        ViewTreeChangeEmitter.unbindWindow();
        return;
      }
      // setWindowStage 可以早于 loadContent；窗口显示后再补装 UIContext 回调。
      if (event === window.WindowEventType.WINDOW_SHOWN || event === window.WindowEventType.WINDOW_ACTIVE) {
        ViewTreeChangeEmitter.installContext();
      }
      ViewTreeChangeEmitter.noteChange('window');
    };

  static configure(eventSender: (eventName: string, data: Object) => void): void {
    ViewTreeChangeEmitter.eventSender = eventSender;
    ViewTreeChangeEmitter.noteChange('resumed');
  }

  static bindWindow(win: window.Window): void {
    if (ViewTreeChangeEmitter.boundWindow !== win) {
      ViewTreeChangeEmitter.unbindWindow();
      ViewTreeChangeEmitter.boundWindow = win;
      ViewTreeChangeEmitter.contextRetries = 0;
      try {
        win.on('windowEvent', ViewTreeChangeEmitter.windowCallback);
      } catch (e) {
        EventStore.shared().record('facet.viewChange.installFailed',
          Params.of('source', 'window').and('error', `${e}`));
      }
    }
    ViewTreeChangeEmitter.installContext();
    ViewTreeChangeEmitter.noteChange('resumed');
  }

  /** 供 ArkWeb 等框架后续接入；与原生布局走同一节流和双通道发送。 */
  static noteChange(source: string): void {
    if (!ViewTreeChangeEmitter.eventSender) return;
    const now = Date.now();
    if (ViewTreeChangeEmitter.trailingTimer < 0 && now - ViewTreeChangeEmitter.lastEmitAt >= ViewTreeChangeEmitter.THROTTLE_MS) {
      ViewTreeChangeEmitter.lastEmitAt = now;
      ViewTreeChangeEmitter.emit(source);
      return;
    }
    if (ViewTreeChangeEmitter.trailingTimer >= 0) return;
    const remaining = Math.max(0, ViewTreeChangeEmitter.THROTTLE_MS - (now - ViewTreeChangeEmitter.lastEmitAt));
    ViewTreeChangeEmitter.trailingTimer = setTimeout(() => {
      ViewTreeChangeEmitter.trailingTimer = -1;
      ViewTreeChangeEmitter.lastEmitAt = Date.now();
      ViewTreeChangeEmitter.emit(source);
    }, remaining);
  }

  static dispose(): void {
    ViewTreeChangeEmitter.unbindWindow();
    if (ViewTreeChangeEmitter.trailingTimer >= 0) clearTimeout(ViewTreeChangeEmitter.trailingTimer);
    ViewTreeChangeEmitter.trailingTimer = -1;
    ViewTreeChangeEmitter.lastEmitAt = 0;
    ViewTreeChangeEmitter.eventSender = null;
  }

  private static emit(source: string): void {
    ViewTreeChangeEmitter.eventSender?.(ViewTreeChangeEmitter.EVENT_NAME,
      new ViewChangeEventData(++ViewTreeChangeEmitter.seq, source));
  }

  private static installContext(): void {
    const win = ViewTreeChangeEmitter.boundWindow;
    if (!win || ViewTreeChangeEmitter.context) return;
    try {
      const context = win.getUIContext();
      const observer = context.getUIObserver();
      ViewTreeChangeEmitter.context = context;
      ViewTreeChangeEmitter.observer = observer;
      if (ViewTreeChangeEmitter.contextRetryTimer >= 0) clearTimeout(ViewTreeChangeEmitter.contextRetryTimer);
      ViewTreeChangeEmitter.contextRetryTimer = -1;
      try { observer.on('didLayout', ViewTreeChangeEmitter.layoutCallback); }
      catch (e) { ViewTreeChangeEmitter.recordInstallFailure('layout', e); }
      try { observer.on('navDestinationUpdate', ViewTreeChangeEmitter.navCallback); }
      catch (e) { ViewTreeChangeEmitter.recordInstallFailure('navigation', e); }
      try { observer.on('routerPageUpdate', ViewTreeChangeEmitter.routerCallback); }
      catch (e) { ViewTreeChangeEmitter.recordInstallFailure('router', e); }
      ViewTreeChangeEmitter.noteChange('resumed');
    } catch (e) {
      if (ViewTreeChangeEmitter.contextRetries === 0) ViewTreeChangeEmitter.recordInstallFailure('arkui', e);
      if (ViewTreeChangeEmitter.contextRetries >= ViewTreeChangeEmitter.CONTEXT_RETRY_MAX
        || ViewTreeChangeEmitter.contextRetryTimer >= 0) return;
      ViewTreeChangeEmitter.contextRetryTimer = setTimeout(() => {
        ViewTreeChangeEmitter.contextRetryTimer = -1;
        ViewTreeChangeEmitter.contextRetries++;
        ViewTreeChangeEmitter.installContext();
      }, ViewTreeChangeEmitter.CONTEXT_RETRY_MS);
    }
  }

  private static recordInstallFailure(source: string, error: Object): void {
    EventStore.shared().record('facet.viewChange.installFailed',
      Params.of('source', source).and('error', `${error}`));
  }

  private static unbindWindow(): void {
    if (ViewTreeChangeEmitter.contextRetryTimer >= 0) clearTimeout(ViewTreeChangeEmitter.contextRetryTimer);
    ViewTreeChangeEmitter.contextRetryTimer = -1;
    const observer = ViewTreeChangeEmitter.observer;
    const win = ViewTreeChangeEmitter.boundWindow;
    ViewTreeChangeEmitter.context = null;
    ViewTreeChangeEmitter.observer = null;
    ViewTreeChangeEmitter.boundWindow = null;
    try { observer?.off('didLayout', ViewTreeChangeEmitter.layoutCallback); } catch (_) {}
    try { observer?.off('navDestinationUpdate', ViewTreeChangeEmitter.navCallback); } catch (_) {}
    try { observer?.off('routerPageUpdate', ViewTreeChangeEmitter.routerCallback); } catch (_) {}
    try { win?.off('windowEvent', ViewTreeChangeEmitter.windowCallback); } catch (_) {}
  }
}
