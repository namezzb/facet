import { ViewDataCaptureContext, ViewDataProviderRegistry } from '../ViewDataProvider';
import { Context } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { display } from '@kit.ArkUI';
import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest, GetScreenshotResult, GetViewScreenshotsResult, HierarchySnapshotResult, HARMONY_STATE_COVERAGE, ViewDetailResult, ViewScreenshotEventPayload, DisplayItem, RectPayload } from '../transport/MessageTypes';
import { Facet } from '../Facet';
import { HierarchyCollector } from '../hierarchy/HierarchyCollector';
import { windowOrderEntry, windowOrderEvidence, windowOrderLevel } from '../hierarchy/WindowOrderEvidence';
import { ArkWebCollector } from '../hierarchy/ArkWebCollector';
import { ComponentSnapshot } from '../hierarchy/ComponentSnapshot';
import { FacetBuiltinPlugin } from './BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestRoute } from './NativeRequestPlugins';

export class CapturePlugin {
  private context: Context;
  constructor(context: Context) { this.context = context; }

  definition(): NativeRequestPlugin {
    return new NativeRequestPlugin(FacetBuiltinPlugin.CAPTURE, [
      new NativeRequestRoute('getScreenshot', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetScreenshot(request.tag)),
      new NativeRequestRoute('getHierarchySnapshot', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetHierarchySnapshot(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('getViewDetail', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetViewDetail(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('getViewScreenshots', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetViewScreenshotsResponse(request.tag, MessageCodec.requestParams(rawText))),
    ]);
  }

  private handleGetScreenshot(tag: number): string {
    // Capture is async in HarmonyOS; return a placeholder that will be replaced
    // when async capture completes. For synchronous response, use cached frame.
    const result: GetScreenshotResult = {
      base64: '',
      width: 0,
      height: 0,
      format: 'png',
    };

    // Attempt synchronous capture via ComponentSnapshot
    try {
      const snapshot = ComponentSnapshot.captureWindowSync(this.context);
      if (snapshot) {
        return MessageCodec.encodeResponse(tag, snapshot);
      }
    } catch (_) {
      // fall through
    }

    return MessageCodec.encodeResponse(tag, result);
  }

  private async handleGetHierarchySnapshot(tag: number, params: Record<string, Object>): Promise<string> {
    const buildStarted = Date.now();
    const d = display.getDefaultDisplaySync();
    const appState = Facet.getAppState();
    const minimal = (params['captureMode'] as string) === 'minimal';
    const main = Facet.getMainWindow();
    const stage = Facet.getWindowStage();
    const windows: window.Window[] = main ? [main] : [];
    if (stage) {
      const subwindows = await stage.getSubWindow();
      for (const win of subwindows) {
        if (await win.isShowing() && win !== main) windows.push(win);
      }
    }
    const prefetchStarted = Date.now();
    if (!minimal) await ArkWebCollector.prefetch();
    const prefetchMs = minimal ? -1 : Date.now() - prefetchStarted;
    const displayId = main ? main.getWindowProperties().displayId ?? d.id : d.id;
    const started = Date.now();
    const before = await CapturePlugin.observeWindowOrder(displayId);
    const treeStarted = Date.now();
    const associatedContext = minimal ? undefined : new ViewDataCaptureContext();
    const dataCapture = associatedContext ? ViewDataProviderRegistry.openCapture(associatedContext) : undefined;
    let displayItems: DisplayItem[];
    try {
      displayItems = windows.length > 0
        ? HierarchyCollector.collectWindows(windows, minimal, dataCapture)
        : HierarchyCollector.collect(minimal, undefined, 0, undefined, 0, 0, dataCapture);
    } finally {
      dataCapture?.close();
    }
    const treeMs = Date.now() - treeStarted;
    const after = await CapturePlugin.observeWindowOrder(displayId);
    const collected: number[] = [];
    for (const item of displayItems) {
      const id = item.arkuiInput?.['windowId'];
      if (typeof id === 'number') collected.push(id);
    }
    const windowOrder = windowOrderEvidence(before, after, collected, displayId, Date.now() - started);
    // Real window levels only. Without them the tree keeps its collection order,
    // and the synthesized keyboard node keeps its place above every window.
    if (windowOrder['state'] === 'known') {
      for (const item of displayItems) {
        const id = item.arkuiInput?.['windowId'];
        if (typeof id === 'number') item.windowLevel = windowOrderLevel(windowOrder, id);
      }
    }
    // 软键盘不在 ArkUI 视图树里(独立系统输入法窗口),按 avoidArea 合成一个顶层节点。
    const kbItem = CapturePlugin.keyboardNodeItem(d.densityPixels);
    if (kbItem) {
      if (windowOrder['state'] === 'known') kbItem.windowLevel = collected.length;
      displayItems.push(kbItem);
    }
    // Measured phases only. `prefetch` does not run in minimal mode, so it is
    // absent rather than reported as 0 ms; nodeCount counts what this response
    // actually carries, including the synthesized keyboard node.
    const diagnostics: Record<string, Object> = {};
    diagnostics['captureMode'] = minimal ? 'minimal' : 'full';
    diagnostics['windowCount'] = windows.length;
    diagnostics['nodeCount'] = CapturePlugin.countDisplayItems(displayItems);
    if (prefetchMs >= 0) diagnostics['webPrefetchMs'] = prefetchMs;
    diagnostics['windowOrderMs'] = Date.now() - started - treeMs;
    diagnostics['treeMs'] = treeMs;
    if (associatedContext) {
      diagnostics['associatedDataProviderMs'] = associatedContext.providerMs;
      diagnostics['associatedDataNodes'] = associatedContext.associatedNodes;
      diagnostics['associatedDataFailures'] = associatedContext.providerFailures;
      diagnostics['associatedDataNativeBindings'] = associatedContext.nativeBindings;
      diagnostics['associatedDataBindingMisses'] = associatedContext.nativeBindingMisses;
      diagnostics['associatedDataInvalidJson'] = associatedContext.invalidJsonCount;
    }
    diagnostics['totalBuildMs'] = Date.now() - buildStarted;
    const result: HierarchySnapshotResult = {
      appInfo: {
        deviceType: 'harmonyos',
        screenScale: d.densityPixels,
        appState: appState,
      },
      displayItems: displayItems,
      sharedAssociatedData: associatedContext?.sharedData,
      windowOrder: windowOrder,
      captureDiagnostics: diagnostics,
      // planning/314 §3.3：本采集器的状态口径，让下游知道「键缺席」在这条链路上算什么。
      stateCoverage: HARMONY_STATE_COVERAGE,
    };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleGetViewDetail(tag: number, params: Record<string, Object>): string {
    const oid = params['oid'] as number | undefined;
    const runtimeId = params['runtimeId'] as string | undefined;
    const item = HierarchyCollector.findItem(oid, runtimeId);
    const result: ViewDetailResult = { view: item };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleGetViewScreenshotsResponse(tag: number, params: Record<string, Object>): string {
    const events = this.viewScreenshotEvents(params);
    const result: GetViewScreenshotsResult = {
      accepted: true,
      totalCount: events.length,
    };
    return MessageCodec.encodeResponse(tag, result);
  }

  private static countDisplayItems(items: DisplayItem[]): number {
    let total = 0;
    for (const item of items) total += 1 + CapturePlugin.countDisplayItems(item.subitems);
    return total;
  }

  private static async observeWindowOrder(displayId: number): Promise<(Record<string, Object> | null)[] | null> {
    try {
      const entries: (Record<string, Object> | null)[] = [];
      for (const win of await window.getWindowsByCoordinate(displayId)) {
        const props = win.getWindowProperties();
        const rect = props.windowRect;
        entries.push(windowOrderEntry(props.id, rect.left, rect.top, rect.width, rect.height, props.touchable));
      }
      return entries;
    } catch (error) {
      console.warn('[FacetSDK] window order unavailable: ' + (error as Error).message);
      return null;
    }
  }

  static keyboardAvoidRectLogical(density: number): RectPayload | null {
    const mainWin = Facet.getMainWindow();
    if (!mainWin || density <= 0) {
      return null;
    }
    try {
      const avoid = mainWin.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
      const b = avoid.bottomRect;
      if (!b || b.height <= 0) {
        return null;
      }
      return {
        x: b.left / density,
        y: b.top / density,
        width: b.width / density,
        height: b.height / density,
      };
    } catch (_) {
      return null;
    }
  }

  private static keyboardNodeItem(density: number): DisplayItem | null {
    const rect = CapturePlugin.keyboardAvoidRectLogical(density);
    if (!rect) {
      return null;
    }
    // frame 的出处（planning/310 §17.41）。鸿蒙这端只有 avoidArea 一条路：拿不到就在
    // 上面 return null，不合成节点、也不猜——所以恒为系统报的那份。哪天加了兜底，
    // 这里必须跟着报另一个 collector，否则又会退回「有断言没出处」。
    const properties: Record<string, Object> = {};
    properties['keyboardFrameSource'] = 'arkui-keyboard-avoid-area';
    const item: DisplayItem = {
      cls: 'SoftKeyboard',
      oid: -987654321,
      frame: rect,
      bounds: { x: 0, y: 0, width: rect.width, height: rect.height },
      alpha: 1,
      isHidden: false,
      accessibilityLabel: '软键盘',
      enabled: false,
      virtual: true,
      properties: properties,
      subitems: [],
    };
    return item;
  }

  viewScreenshotEvents(params: Record<string, Object>): ViewScreenshotEventPayload[] {
    // TODO: Phase 2 — implement per-component screenshots
    return [];
  }
}
