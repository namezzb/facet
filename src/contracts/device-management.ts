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
export interface DeviceManagement {
  target(target: DeviceTarget): { target: DeviceTarget; authorityTarget: string; scope: 'platform-serial' };
  apps(target: DeviceTarget, options?: ReadOptions & { withVersion?: boolean; includeSystem?: boolean }): Promise<AppInventory>;
  perform(request: DeviceOperationRequest, options?: ReadOptions): Promise<DeviceOperationReceipt>;
}
export type ManagedPlatformKind = Exclude<PlatformKind, 'ios-usb'>;
export const deviceManagement: Record<ManagedPlatformKind, ServiceRef<DeviceManagement>> = {
  android: { name: 'facet.device-management.android' },
  harmony: { name: 'facet.device-management.harmony' },
  'ios-simulator': { name: 'facet.device-management.ios-simulator' },
};
