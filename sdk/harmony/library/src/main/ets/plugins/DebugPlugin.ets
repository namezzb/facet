import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest, RawCommandResult, SetTouchVisualizerResult, OkResult, PopupShieldConfigPayload, PopupShieldResponsePayload, WindowSecureBypassResponsePayload } from '../transport/MessageTypes';
import { EventStore, Params } from '../EventStore';
import { PopupShieldStore } from '../PopupShieldStore';
import { TouchVisualizerOverlay } from '../highlight/TouchVisualizerOverlay';
import { TouchVisualizerState } from '../transport/TouchVisualizerPolicy';
import { drawTouchVisualizer } from '../transport/TouchVisualizerDraw';
import { DeviceTouchEmitter } from '../DeviceTouchEmitter';
import { WindowSecureBypass } from '../WindowSecureBypass';
import { FacetBuiltinPlugin } from './BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestRoute } from './NativeRequestPlugins';

export class DebugPlugin {
  private deviceTouchDemandSource: string;
  constructor(source: string) { this.deviceTouchDemandSource = source; }

  definition(): NativeRequestPlugin {
    return new NativeRequestPlugin(FacetBuiltinPlugin.DEBUG, [
      new NativeRequestRoute('rawCommand', async (request: WsRequest, rawText: string): Promise<string> => this.handleRawCommand(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('setTouchVisualizer', async (request: WsRequest, rawText: string): Promise<string> => this.handleSetTouchVisualizer(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('drawTouchVisualizer', async (request: WsRequest, rawText: string): Promise<string> => this.handleDrawTouchVisualizer(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('setDeviceTouchMute', async (request: WsRequest, rawText: string): Promise<string> => this.handleSetDeviceTouchMute(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('getPopupShield', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetPopupShield(request.tag)),
      new NativeRequestRoute('setPopupShield', async (request: WsRequest, rawText: string): Promise<string> => this.handleSetPopupShield(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('getWindowSecureBypass', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetWindowSecureBypass(request.tag)),
      new NativeRequestRoute('setWindowSecureBypass', async (request: WsRequest, rawText: string): Promise<string> => this.handleSetWindowSecureBypass(request.tag, MessageCodec.requestParams(rawText))),
    ]);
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

  private handleSetDeviceTouchMute(tag: number, params: Record<string, Object>): string {
    const durationMs = Number(params['durationMs'] ?? 0);
    DeviceTouchEmitter.mute(durationMs);
    const result: OkResult = { ok: true };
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
