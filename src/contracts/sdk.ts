import type { ServiceRef } from '../runtime/contracts.js';

/** This surface is deliberately read-only. Device writes require a separate authority-bound contract. */
export const sdkReadMethods = ['getDeviceInfo', 'getHierarchySnapshot', 'getScreenshot', 'getViewDetail', 'getWindowGeometry'] as const;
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
