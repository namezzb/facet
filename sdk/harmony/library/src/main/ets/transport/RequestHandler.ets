import { ViewDataCaptureContext, ViewDataProviderRegistry } from '../ViewDataProvider';
import { Context } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { display } from '@kit.ArkUI';
// 本 HAR 自己的 BuildProfile（模块根，hvigor 每次构建生成）；写 'BuildProfile' 会解析到宿主 HAP 的那份。
import { HAR_VERSION } from '../../../../BuildProfile';
import { MessageCodec } from './MessageCodec';
import {
  WsRequest,
  GetDeviceInfoResult,
  GetScreenshotResult,
  GetViewScreenshotsResult,
  HierarchySnapshotResult,
  HARMONY_STATE_COVERAGE,
  ViewDetailResult,
  ViewScreenshotEventPayload,
  RawCommandResult,
  SelectViewResult,
  SetTouchVisualizerResult,
  EventsResult,
  HitTestAndHighlightAtPointResult,
  HitTestAnnotationEntry,
  DisplayItem,
  RectPayload,
  SelectedViewIdentity,
  OkResult,
  PopupShieldConfigPayload,
  PopupShieldResponsePayload,
  WindowSecureBypassResponsePayload,
} from './MessageTypes';
import { FacetConfiguration } from '../Configuration';
import { Facet } from '../Facet';
import { EventStore, Params } from '../EventStore';
import { StableDeviceId } from '../StableDeviceId';
import { DeviceModel } from '../DeviceModel';
import { PopupShieldStore } from '../PopupShieldStore';
import { HierarchyCollector } from '../hierarchy/HierarchyCollector';
import { windowOrderEntry, windowOrderEvidence, windowOrderLevel } from '../hierarchy/WindowOrderEvidence';
import { ArkWebCollector } from '../hierarchy/ArkWebCollector';
import { ComponentSnapshot } from '../hierarchy/ComponentSnapshot';
import { HighlightOverlay } from '../highlight/HighlightOverlay';
import { TouchVisualizerOverlay } from '../highlight/TouchVisualizerOverlay';
import { TouchVisualizerState } from './TouchVisualizerPolicy';
import { drawTouchVisualizer } from './TouchVisualizerDraw';
import { DeviceTouchEmitter } from '../DeviceTouchEmitter';
import { bundleManager } from '@kit.AbilityKit';
import { DevicePluginRuntime } from '../DevicePluginRuntime';
import { WindowSecureBypass } from '../WindowSecureBypass';

export class RequestHandler {
  private context: Context;
  private configuration: FacetConfiguration;
  private deviceTouchDemandSource: string;

  constructor(context: Context, configuration: FacetConfiguration, deviceTouchDemandSource: string) {
    this.context = context;
    this.configuration = configuration;
    this.deviceTouchDemandSource = deviceTouchDemandSource;
  }

  /** 控制腿断开后立即清零；重连由 Core/Gateway 的 authoritative config 重放。 */
  clearDeviceTouchDemand(): void {
    DeviceTouchEmitter.setListeningDemand(this.deviceTouchDemandSource, false);
  }

  async dispatch(request: WsRequest, rawText: string): Promise<string> {
    try {
      switch (request.method) {
        case 'getDeviceInfo':
          return this.handleGetDeviceInfo(request.tag);
        case 'getScreenshot':
          return this.handleGetScreenshot(request.tag);
        case 'getHierarchySnapshot':
          return await this.handleGetHierarchySnapshot(request.tag, MessageCodec.requestParams(rawText));
        case 'getViewDetail':
          return this.handleGetViewDetail(request.tag, MessageCodec.requestParams(rawText));
        case 'getViewScreenshots':
          return this.handleGetViewScreenshotsResponse(request.tag, MessageCodec.requestParams(rawText));
        case 'rawCommand':
          return this.handleRawCommand(request.tag, MessageCodec.requestParams(rawText));
        case 'selectView':
          return this.handleSelectView(request.tag, MessageCodec.requestParams(rawText));
        case 'setTouchVisualizer':
          return this.handleSetTouchVisualizer(request.tag, MessageCodec.requestParams(rawText));
        case 'drawTouchVisualizer':
          return this.handleDrawTouchVisualizer(request.tag, MessageCodec.requestParams(rawText));
        case 'setDeviceTouchMute':
          return this.handleSetDeviceTouchMute(request.tag, MessageCodec.requestParams(rawText));
        case 'getEvents':
          return this.handleGetEvents(request.tag, MessageCodec.requestParams(rawText));
        case 'getPopupShield':
          return this.handleGetPopupShield(request.tag);
        case 'setPopupShield':
          return this.handleSetPopupShield(request.tag, MessageCodec.requestParams(rawText));
        case 'getWindowSecureBypass':
          return this.handleGetWindowSecureBypass(request.tag);
        case 'setWindowSecureBypass':
          return this.handleSetWindowSecureBypass(request.tag, MessageCodec.requestParams(rawText));
        case 'hitTestAndHighlightAtPoint':
          return this.handleHitTestAndHighlightAtPoint(request.tag, MessageCodec.requestParams(rawText));
        default:
          return MessageCodec.encodeError(request.tag, 'E_UNKNOWN_METHOD', `unknown method: ${request.method}`);
      }
    } catch (e) {
      const msg = (e instanceof Error) ? e.message : String(e);
      return MessageCodec.encodeError(request.tag, 'E_HANDLER', msg);
    }
  }

  viewScreenshotEvents(params: Record<string, Object>): ViewScreenshotEventPayload[] {
    // TODO: Phase 2 — implement per-component screenshots
    return [];
  }

  handleHitTestAndHighlight(params: Record<string, Object>): HitTestAndHighlightAtPointResult {
    const pointObj = params['point'] as Record<string, Object> | undefined;
    if (!pointObj) {
      const err: HitTestAndHighlightAtPointResult = { ok: false, highlighted: false, error: 'missing point' };
      return err;
    }
    const px = Number(pointObj['x'] ?? 0);
    const py = Number(pointObj['y'] ?? 0);

    const hitItems = HierarchyCollector.hitTest(px, py);
    const hitStack = hitItems.map((item: DisplayItem): HitTestAnnotationEntry => this.hitTestEntry(item));
    const deepest = hitItems.length > 0 ? hitItems[hitItems.length - 1] : null;

    if (!deepest) {
      const miss: HitTestAndHighlightAtPointResult = { ok: true, highlighted: false, hitStack: hitStack };
      return miss;
    }

    const d = deepest as DisplayItem;
    const target = this.hitTestEntry(d);

    const highlightParams = params['highlight'] as Record<string, Object> | undefined;
    const colorHex = (highlightParams?.['color'] as string) ?? '#5B8CFF';
    const hlDuration = (highlightParams?.['durationMs'] as number) ?? 900;
    HighlightOverlay.show(d.frame, d.oid, colorHex, hlDuration);

    const result: HitTestAndHighlightAtPointResult = {
      ok: true,
      target: target,
      hitStack: hitStack,
      highlighted: true,
    };
    return result;
  }

  private handleHitTestAndHighlightAtPoint(tag: number, params: Record<string, Object>): string {
    const result = this.handleHitTestAndHighlight(params);
    return MessageCodec.encodeResponse(tag, result);
  }

  private hitTestEntry(item: DisplayItem): HitTestAnnotationEntry {
    const entry: HitTestAnnotationEntry = {
      runtimeId: `@harmony${item.source ? '-' + item.source : ''}-${item.oid}`,
      nativeOid: item.oid,
      className: item.cls,
      frame: { x: item.frame.x, y: item.frame.y, w: item.frame.width, h: item.frame.height },
    };
    if (item.text && item.text.length > 0) entry.text = item.text;
    if (item.accessibilityIdentifier && item.accessibilityIdentifier.length > 0) {
      entry.accessibilityId = item.accessibilityIdentifier;
    }
    return entry;
  }

  // --- Handlers ---

  private handleGetDeviceInfo(tag: number): string {
    const d = display.getDefaultDisplaySync();
    let bundleInfo: bundleManager.BundleInfo | null = null;
    try {
      bundleInfo = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    } catch (_) {
      // ignore
    }

    let screenW = d.width / d.densityPixels;
    let screenH = d.height / d.densityPixels;
    const mainWin = Facet.getMainWindow();
    if (mainWin) {
      try {
        const rect = mainWin.getWindowProperties().windowRect;
        screenW = rect.width / d.densityPixels;
        screenH = rect.height / d.densityPixels;
      } catch (_) {
        // fall back to display size
      }
    }

    const result: GetDeviceInfoResult = {
      deviceType: 'harmonyos',
      deviceName: DeviceModel.marketName(),
      deviceModel: DeviceModel.marketName(),
      modelIdentifier: DeviceModel.modelIdentifier(),
      osVersion: DeviceModel.osVersion(),
      appBundleId: bundleInfo?.name ?? 'unknown',
      appVersion: bundleInfo?.versionName ?? '0',
      screenWidth: screenW,
      screenHeight: screenH,
      screenScale: d.densityPixels,
      sdkVersion: this.configuration.sdkVersion,
      sdkPackageVersion: HAR_VERSION,
      devicePluginRuntimeVersion: DevicePluginRuntime.RUNTIME_VERSION,
      stableDeviceId: StableDeviceId.getCached(),
      harmonyWallTsMs: Date.now(),
      applicationState: Facet.getApplicationStateCode(),
    };
    const applicationDeviceId = this.configuration.applicationDeviceId ?? Facet.getApplicationDeviceId();
    if (applicationDeviceId) {
      result.applicationDeviceId = applicationDeviceId;
    }
    return MessageCodec.encodeResponse(tag, result);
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
    const before = await RequestHandler.observeWindowOrder(displayId);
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
    const after = await RequestHandler.observeWindowOrder(displayId);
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
    const kbItem = RequestHandler.keyboardNodeItem(d.densityPixels);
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
    diagnostics['nodeCount'] = RequestHandler.countDisplayItems(displayItems);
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

  private static countDisplayItems(items: DisplayItem[]): number {
    let total = 0;
    for (const item of items) total += 1 + RequestHandler.countDisplayItems(item.subitems);
    return total;
  }

  /**
   * One read of this application's visible windows, high to low. A limited device
   * or an abnormal window service throws (801/1300003); that is an absent
   * observation, never an empty window list.
   */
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

  /** 软键盘遮挡矩形(逻辑像素);不可见返回 null。frame 与 hierarchy 同空间(÷densityPixels)。 */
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
    const rect = RequestHandler.keyboardAvoidRectLogical(density);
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

  private handleRawCommand(tag: number, params: Record<string, Object>): string {
    const command = (params['command'] as string) ?? (params['type'] as string) ?? 'rawCommand';
    const contentType = (params['contentType'] as string) ?? 'application/json';
    const content = (params['content'] as string) ?? JSON.stringify(params);
    const result: RawCommandResult = { ok: true, command: command, content: content, contentType: contentType };
    EventStore.shared().record('facet.rawCommand',
      Params.of('command', command).and('contentType', contentType));
    return MessageCodec.encodeResponse(tag, result);
  }



  private handleSelectView(tag: number, params: Record<string, Object>): string {
    if (params['clear'] === true) {
      HighlightOverlay.clear();
      const cleared: SelectViewResult = { ok: true, cleared: true };
      return MessageCodec.encodeResponse(tag, cleared);
    }

    const oid = params['oid'] as number | undefined;
    const runtimeId = params['runtimeId'] as string | undefined;
    const item = HierarchyCollector.findItem(oid, runtimeId);

    if (!item) {
      const notFound: SelectViewResult = { ok: false, error: 'view not found' };
      return MessageCodec.encodeResponse(tag, notFound);
    }

    const selected: SelectedViewIdentity = {
      // 必须与 hitTestEntry 同格式：少了 source 段，客户端拿 hitTest 的 runtimeId
      // 回调 selectView 后会得到一个对不上的 id，后续 findItem 直接查不到。
      runtimeId: `@harmony${item.source ? '-' + item.source : ''}-${item.oid}`,
      oid: item.oid,
      className: item.cls,
      frame: item.frame,
    };
    const durationMs = (params['durationMs'] as number) ?? 2000;
    HighlightOverlay.show(item.frame, item.oid, '#5B8CFF', durationMs);
    const result: SelectViewResult = { ok: true, selected: selected };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleSetTouchVisualizer(tag: number, params: Record<string, Object>): string {
    const config = (params['config'] as Record<string, Object>) ?? params;
    // 此前这里把 config 直接丢掉、还无条件回 ok:true —— server 以为配好了，设备上却
    // 永远没有触点（planning/219 记的那个盲区）。现在真的存下来并按它绘制。
    TouchVisualizerState.apply(config);
    const deviceTouchListening = config['deviceTouchListening'] as boolean | undefined;
    if (deviceTouchListening !== undefined) {
      DeviceTouchEmitter.setListeningDemand(this.deviceTouchDemandSource, deviceTouchListening);
    }
    const enabled = TouchVisualizerState.currentEnabled();
    const mode = TouchVisualizerState.currentMode();
    // 不再需要设备端绘制时立刻清掉残留浮层，否则切档后旧触点会挂到 TTL 才消失。
    if (!TouchVisualizerState.usesDeviceOverlay()) {
      TouchVisualizerOverlay.clear();
    }
    // 鸿蒙上「设备端绘制」与「人手触摸监听」两层不能共存，只能二选一 ——
    // 判据与理由见 `DeviceTouchEmitter.setDeviceOverlayActive`。
    DeviceTouchEmitter.setDeviceOverlayActive(TouchVisualizerState.usesDeviceOverlay());
    const result: SetTouchVisualizerResult = { ok: true, enabled: enabled, mode: mode };
    EventStore.shared().record('facet.touchVisualizer.updated',
      Params.of('enabled', enabled).and('mode', mode));
    return MessageCodec.encodeResponse(tag, result);
  }

  /**
   * 只画不注入（planning/243 §4.5）。
   *
   * 鸿蒙的输入走设备面（hoscrcpy / hdc-uitest），SDK 不参与注入，也就看不到那一笔 ——
   * server 于是另发这一条，让设备端触点不再依赖「输入恰好走 SDK 腿」。
   * 复用 `drawTouchVisualizer`：与 `inputCommand` 那条路进的是同一段绘制，
   * 两条路画出来必然一致。
   */
  private handleDrawTouchVisualizer(tag: number, params: Record<string, Object>): string {
    const command = params['command'] as Record<string, Object> | undefined;
    if (!command) {
      return MessageCodec.encodeError(tag, 'E_INVALID_PARAMS', 'drawTouchVisualizer requires command');
    }
    const kind = command['kind'] as string ?? 'unknown';
    const source = (params['source'] as string) ?? 'agent';
    drawTouchVisualizer(kind, command, source);
    const result: SetTouchVisualizerResult = {
      ok: true,
      enabled: TouchVisualizerState.currentEnabled(),
      mode: TouchVisualizerState.currentMode(),
    };
    return MessageCodec.encodeResponse(tag, result);
  }

  /**
   * 注入回声静音（planning/258 Q4）：接下来这段时间的物理触点不当人手。
   *
   * server 在注入**之前**发这条。鸿蒙的注入走设备面（hoscrcpy / hdc-uitest），
   * 在 OS 层产生的就是真实触摸，`DeviceTouchEmitter` 分不清来源 —— 不静音的话
   * 用户在 LiveView 上拖一下，设备端会把它当人手再画一遍。
   *
   * 无条件回 `ok: true`：这是个 fire-and-forget 的招呼，server 侧压根不等它
   * （`input-echo-mute.ts` 里 `void ... .catch()`）。真正会失败的是「方法不存在」，
   * 而那已经由 `dispatch` 的 default 分支报 `E_UNKNOWN_METHOD` 了 —— 在这里再编一个
   * 「静音成功了没有」的布尔值没有事实依据。
   */
  private handleSetDeviceTouchMute(tag: number, params: Record<string, Object>): string {
    const durationMs = Number(params['durationMs'] ?? 0);
    DeviceTouchEmitter.mute(durationMs);
    const result: OkResult = { ok: true };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleGetEvents(tag: number, params: Record<string, Object>): string {
    const sinceEventId = params['sinceEventId'] as string | undefined;
    const events = EventStore.shared().list(sinceEventId);
    const result: EventsResult = { events: events as Object[] };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleGetPopupShield(tag: number): string {
    // PopupShieldStore.get() is async but we need sync response —
    // return cached defaults for now
    const configPayload: PopupShieldConfigPayload = { pasteboard: true, permissionPrompts: true };
    const result: PopupShieldResponsePayload = { ok: true, config: configPayload };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleSetPopupShield(tag: number, params: Record<string, Object>): string {
    const config = (params['config'] as Record<string, Object>) ?? params;
    // Fire and forget the async store update
    PopupShieldStore.set(config);
    const pasteboardVal = (config['pasteboard'] as boolean) ?? true;
    const permissionVal = (config['permissionPrompts'] as boolean) ?? true;
    const configPayload: PopupShieldConfigPayload = {
      pasteboard: pasteboardVal,
      permissionPrompts: permissionVal,
    };
    const result: PopupShieldResponsePayload = { ok: true, config: configPayload };
    EventStore.shared().record('facet.popupShield.updated',
      Params.of('pasteboard', pasteboardVal).and('permissionPrompts', permissionVal));
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleGetWindowSecureBypass(tag: number): string {
    return MessageCodec.encodeResponse(tag, this.windowSecureBypassResponse());
  }

  private handleSetWindowSecureBypass(tag: number, params: Record<string, Object>): string {
    const enabled = params['enabled'];
    if (typeof enabled !== 'boolean') {
      return MessageCodec.encodeError(
        tag,
        'E_WINDOW_SECURE_BYPASS_BAD_CONFIG',
        'params.enabled must be a boolean',
      );
    }
    WindowSecureBypass.setEnabled(enabled);
    EventStore.shared().record('facet.windowSecureBypass.updated', Params.of('enabled', enabled));
    return MessageCodec.encodeResponse(tag, this.windowSecureBypassResponse());
  }

  private windowSecureBypassResponse(): WindowSecureBypassResponsePayload {
    return {
      ok: true,
      enabled: WindowSecureBypass.enabled(),
    };
  }
}
