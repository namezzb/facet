import type { ServiceRef } from '../runtime/contracts.js';
import { FacetError } from './errors.js';

/** This surface is deliberately read-only. Device writes require a separate authority-bound contract. */
export const sdkReadMethods = ['getDeviceInfo', 'getHierarchySnapshot', 'getScreenshot', 'getViewDetail', 'getWindowGeometry', 'getEvents', 'readConsoleLogs', 'getAlertWatcher', 'getDebugLeases', 'getPopupShield', 'getWindowSecureBypass', 'devicePluginListCapabilities', 'getBuiltinPlugins'] as const;
export type SdkReadMethod = typeof sdkReadMethods[number];
export interface ReadOptions { signal?: AbortSignal; timeoutMs?: number }
export interface SdkIdentity {
  deviceType: string;
  appBundleId: string;
  stableDeviceId: string;
  screenWidth: number;
  screenHeight: number;
  screenScale: number;
  /** Preserve all fields supplied by the SDK, including unknown extensions. */
  [key: string]: unknown;
}
export interface SdkConnection {
  describe(): { sessionId: string; connected: boolean; pending: number; identity: SdkIdentity };
  read(method: SdkReadMethod, params?: Record<string, unknown>, options?: ReadOptions): Promise<unknown>;
}
export const sdkConnection: ServiceRef<SdkConnection> = { name: 'facet.sdk.connection' };

export function decodeSdkIdentity(value: unknown): SdkIdentity {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new FacetError('E_SDK_IDENTITY', 'Expected SDK identity object');
  const info = value as Record<string, unknown>;
  if (!['deviceType', 'appBundleId', 'stableDeviceId'].every(key => typeof info[key] === 'string' && info[key].length > 0)
    || !['screenWidth', 'screenHeight', 'screenScale'].every(key => typeof info[key] === 'number' && Number.isFinite(info[key]) && info[key] > 0)) {
    throw new FacetError('E_SDK_IDENTITY', 'SDK identity is missing required device, app or screen fields');
  }
  return info as SdkIdentity;
}
