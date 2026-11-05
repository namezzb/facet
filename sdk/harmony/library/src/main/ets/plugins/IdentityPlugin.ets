import { display } from '@kit.ArkUI';
import { HAR_VERSION } from '../../../../BuildProfile';
import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest, GetDeviceInfoResult } from '../transport/MessageTypes';
import { FacetConfiguration } from '../Configuration';
import { Facet } from '../Facet';
import { StableDeviceId } from '../StableDeviceId';
import { DeviceModel } from '../DeviceModel';
import { bundleManager } from '@kit.AbilityKit';
import { DevicePluginRuntime } from '../DevicePluginRuntime';
import { FacetBuiltinPlugin } from './BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestRoute } from './NativeRequestPlugins';

export class IdentityPlugin {
  private configuration: FacetConfiguration;
  constructor(configuration: FacetConfiguration) { this.configuration = configuration; }

  definition(): NativeRequestPlugin {
    return new NativeRequestPlugin(FacetBuiltinPlugin.IDENTITY, [
      new NativeRequestRoute('getDeviceInfo', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetDeviceInfo(request.tag)),
    ]);
  }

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
}
