import { Context } from '@kit.AbilityKit';
import { FacetConfiguration } from '../Configuration';
import { DeviceTouchEmitter } from '../DeviceTouchEmitter';
import { MessageCodec } from './MessageCodec';
import { WsRequest } from './MessageTypes';
import { FacetBuiltinPlugin } from '../plugins/BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestPlugins, NativeRequestRoute } from '../plugins/NativeRequestPlugins';
import { IdentityPlugin } from '../plugins/IdentityPlugin';
import { CapturePlugin } from '../plugins/CapturePlugin';
import { InspectPlugin } from '../plugins/InspectPlugin';
import { EventsPlugin } from '../plugins/EventsPlugin';
import { DebugPlugin } from '../plugins/DebugPlugin';

/** Composition only. Transport-owned asynchronous routes share the same gate. */
export class RequestHandler {
  private plugins: NativeRequestPlugins;
  private deviceTouchDemandSource: string;

  constructor(context: Context, configuration: FacetConfiguration, deviceTouchDemandSource: string) {
    this.deviceTouchDemandSource = deviceTouchDemandSource;
    this.plugins = new NativeRequestPlugins(configuration.builtInPlugins, [
      new IdentityPlugin(configuration).definition(),
      new CapturePlugin(context).definition(),
      new InspectPlugin().definition(),
      new EventsPlugin().definition(),
      new DebugPlugin(deviceTouchDemandSource).definition(),
      new NativeRequestPlugin(FacetBuiltinPlugin.INPUT, [
        new NativeRequestRoute('inputCommand'), new NativeRequestRoute('setOrientation'),
      ]),
      new NativeRequestPlugin(FacetBuiltinPlugin.MEDIA, [
        new NativeRequestRoute('startLiveView'), new NativeRequestRoute('stopLiveView'),
        new NativeRequestRoute('updateLiveView'), new NativeRequestRoute('requestKeyframe'),
      ]),
      new NativeRequestPlugin(FacetBuiltinPlugin.EXTENSIONS, [
        new NativeRequestRoute('devicePluginListCapabilities'), new NativeRequestRoute('devicePluginInvoke'),
        new NativeRequestRoute('devicePluginCancel'), new NativeRequestRoute('devicePluginSubscribe'),
        new NativeRequestRoute('devicePluginUnsubscribe'),
      ]),
    ]);
  }

  clearDeviceTouchDemand(): void {
    DeviceTouchEmitter.setListeningDemand(this.deviceTouchDemandSource, false);
  }

  rejection(request: WsRequest): string | null { return this.plugins.rejection(request); }

  async dispatch(request: WsRequest, rawText: string): Promise<string> {
    try {
      return await this.plugins.dispatch(request, rawText);
    } catch (error) {
      return MessageCodec.encodeError(request.tag, 'E_HANDLER', (error as Error).message ?? String(error));
    }
  }
}
