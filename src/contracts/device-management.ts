import type { ServiceRef } from '../runtime/contracts.js';
import type { PlatformKind } from './platform.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';

export interface DeviceTarget { platform: PlatformKind; serial: string }
/** Local transport scope. No implicit equivalence with SDK IDs or network/USB aliases. */
export function platformAuthorityTarget(target: DeviceTarget): string {
  return JSON.stringify(['platform', target.platform, target.serial]);
}
export interface InstalledApp { bundleId: string; name: string; version?: string; build?: string; system?: boolean }
export interface AppInventory { target: DeviceTarget; apps: InstalledApp[]; includesSystem: boolean; versionDetailsRequested: boolean; warnings: string[] }
export type DeviceOperation =
  | { kind: 'launch'; bundleId: string; activity?: string; abilityName?: string; args?: string[] }
  | { kind: 'stop' | 'uninstall'; bundleId: string }
  | { kind: 'install'; path: string; sha256?: string }
  | { kind: 'wake' | 'sleep' }
  | { kind: 'rotate'; orientation: 'portrait' | 'landscape' }
  | { kind: 'setLocation'; latitude: number; longitude: number }
  | { kind: 'resetLocation' }
  | { kind: 'reboot' };
export interface DeviceOperationRequest { target: DeviceTarget; task: TaskProof; lease: LeaseGrant; operation: DeviceOperation }
export interface DeviceOperationReceipt {
  state: 'acknowledged' | 'not-dispatched' | 'unknown';
  target: DeviceTarget;
  startedAt: string;
  completedAt: string;
  /** Completed command outputs, not proof of final App/OS state. */
  steps: Array<{ operation: string; output: string }>;
  observations?: Record<string, unknown>;
  error?: { code: string; message: string };
  warnings?: string[];
}
/**
 * 通用设备命令逃生舱：argv 直传平台工具（工具与寻址由 host 解析），非语义化原语的替代品。
 * 只读形态（`shell <只读二进制>`）免 task/lease；其余按写入对待，必须携带使用权。
 */
export interface DeviceExecRequest {
  target: DeviceTarget;
  /** 平台工具名与设备寻址之后的参数；不写工具路径，不过宿主 shell。 */
  argv: string[];
  task?: TaskProof;
  lease?: LeaseGrant;
  timeoutMs?: number;
}
export interface DeviceExecReceipt {
  state: 'acknowledged' | 'not-dispatched' | 'unknown';
  target: DeviceTarget;
  /** 实际执行的参数（含 host 补的设备寻址，不含二进制路径），审计与排查靠它。 */
  resolvedArgv: string[];
  /** 非 0 退出是设备侧事实（如 pm list 找不到包），不是调用失败。 */
  exitCode: number;
  stdout: string;
  stderr?: string;
  startedAt: string;
  completedAt: string;
  error?: { code: string; message: string };
}
export interface DeviceManagement {
  target(target: DeviceTarget): { target: DeviceTarget; authorityTarget: string; scope: 'platform-serial' };
  apps(target: DeviceTarget, options?: ReadOptions & { withVersion?: boolean; includeSystem?: boolean }): Promise<AppInventory>;
  perform(request: DeviceOperationRequest, options?: ReadOptions): Promise<DeviceOperationReceipt>;
  exec(request: DeviceExecRequest, options?: ReadOptions): Promise<DeviceExecReceipt>;
}
export type ManagedPlatformKind = PlatformKind;
export const deviceManagement: Record<ManagedPlatformKind, ServiceRef<DeviceManagement>> = {
  android: { name: 'facet.device-management.android' },
  harmony: { name: 'facet.device-management.harmony' },
  'ios-simulator': { name: 'facet.device-management.ios-simulator' },
  'ios-usb': { name: 'facet.device-management.ios-usb' },
};
