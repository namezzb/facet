import type { ServiceRef } from '../runtime/contracts.js';
import type { DeviceTarget } from './device-management.js';
import type { ReadOptions } from './sdk.js';

export type LogPlatform = 'android' | 'harmony' | 'ios-usb';
export interface LogEntry {
  type: 'log' | 'diagnostic'; sequence: number; timestamp: string; receivedAt: string;
  timestampOrigin: 'device' | 'inferred-device' | 'host';
  level: 'debug' | 'info' | 'warn' | 'error'; message: string;
  processId?: number; threadId?: number; tag?: string; domain?: string; subsystem?: string;
}
export interface LogCaptureRequest {
  target: DeviceTarget; bundleId: string; durationMs: number;
  maxEntries?: number; maxBytes?: number; tunnelInfoPort?: number;
  filter?: { minLevel?: LogEntry['level']; contains?: string; tag?: string };
}
export interface LogCaptureResult {
  target: DeviceTarget; bundleId: string; backend: 'logcat' | 'hilog' | 'ostrace';
  startedAt: string; completedAt: string; reason: 'duration' | 'budget' | 'cancelled' | 'exit' | 'error';
  readerConfirmed: boolean; effectiveFilter: string; restartTracking: false;
  bytes: number; rawBytes: number; filtered: number; discarded: number; truncated: boolean;
  exitCode: number | null; signal: string | null; entries: LogEntry[]; warnings: string[];
}
export interface DeviceLogs { capture(request: LogCaptureRequest, options?: ReadOptions): Promise<LogCaptureResult> }
export const deviceLogs: Record<LogPlatform, ServiceRef<DeviceLogs>> = {
  android: { name: 'facet.logs.android' }, harmony: { name: 'facet.logs.harmony' }, 'ios-usb': { name: 'facet.logs.ios-usb' },
};
