import type { ServiceRef } from '../runtime/contracts.js';
import type { ReadOptions } from './sdk.js';

export type PlatformKind = 'android' | 'harmony' | 'ios-simulator' | 'ios-usb';
export interface PlatformDevice {
  /** Platform transport identity. Not an SDK stableDeviceId or authority target. */
  id: string;
  serial: string;
  state: 'online' | 'offline' | 'unauthorized' | 'unknown';
  name?: string;
  metadata: Record<string, unknown>;
}
export interface PlatformInventory {
  platform: PlatformKind;
  observedAt: string;
  devices: PlatformDevice[];
  /** Successful inventory never implies App SDK readiness. */
  sdkProbed: false;
}
export interface PlatformDoctor {
  platform: PlatformKind;
  state: 'available' | 'unavailable';
  executable?: string;
  version?: string;
  error?: { code: string; message: string };
  /** Failure-scene evidence captured at the moment of failure (e.g. adb server ACK diagnostics); bounded, read-only. */
  evidence?: Record<string, unknown>;
}
export interface PlatformReadiness {
  platform: PlatformKind; serial: string; observedAt: string;
  presence: 'ready' | 'not-ready' | 'unknown';
  channel: 'ready' | 'not-ready' | 'unknown';
  pairing: 'ready' | 'not-ready' | 'not-applicable' | 'unknown';
  sdk: 'unknown';
  details: Record<string, unknown>;
}
export interface PlatformDiscovery {
  inventory(options?: ReadOptions): Promise<PlatformInventory>;
  doctor(options?: ReadOptions): Promise<PlatformDoctor>;
  readiness(serial: string, options?: ReadOptions): Promise<PlatformReadiness>;
}
export const platformDiscovery: Record<PlatformKind, ServiceRef<PlatformDiscovery>> = {
  android: { name: 'facet.platform.android' },
  harmony: { name: 'facet.platform.harmony' },
  'ios-simulator': { name: 'facet.platform.ios-simulator' },
  'ios-usb': { name: 'facet.platform.ios-usb' },
};
