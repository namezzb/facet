import { deviceInfo } from '@kit.BasicServicesKit';

export class DeviceModel {
  static marketName(): string {
    return deviceInfo.marketName || deviceInfo.productModel || 'HarmonyOS Device';
  }

  static modelIdentifier(): string {
    return `${deviceInfo.brand}/${deviceInfo.productModel}/${deviceInfo.manufacture}`;
  }

  static osVersion(): string {
    return deviceInfo.osFullName || `HarmonyOS ${deviceInfo.sdkApiVersion}`;
  }

  static deviceType(): string {
    return deviceInfo.deviceType || 'default';
  }
}
