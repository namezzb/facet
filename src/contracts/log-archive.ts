import type { ServiceRef } from '../runtime/contracts.js';
import type { DeviceTarget } from './device-management.js';
import type { LogCaptureRequest, LogEntry, LogPlatform } from './logs.js';

export interface LogMarker { type: 'marker'; sequence: number; timestamp: string; label: string; data?: Record<string, unknown> }
export type ArchivedLogEntry = ({ type: 'log' | 'diagnostic'; archiveSequence: number } & LogEntry) | LogMarker;
export interface LogArchiveSummary {
  id: string; platform: LogPlatform; target: DeviceTarget; bundleId: string;
  state: 'running' | 'completed' | 'stopped' | 'failed'; startedAt: string; completedAt?: string;
  entries: number; markers: number; bytes: number; segments: number; error?: string;
}
export interface LogArchive {
  start(request: Omit<LogCaptureRequest, 'durationMs'> & { durationMs: number; segmentBytes?: number }): Promise<LogArchiveSummary>;
  mark(id: string, label: string, data?: Record<string, unknown>): Promise<LogMarker>;
  stop(id: string): Promise<LogArchiveSummary>;
  list(): Promise<LogArchiveSummary[]>;
  read(id: string, options?: { after?: number; limit?: number }): Promise<{ summary: LogArchiveSummary; entries: ArchivedLogEntry[]; cursor: number }>;
  export(id: string): Promise<Uint8Array>;
}
export const logArchive: Record<LogPlatform, ServiceRef<LogArchive>> = {
  android: { name: 'facet.log-archive.android' }, harmony: { name: 'facet.log-archive.harmony' }, 'ios-usb': { name: 'facet.log-archive.ios-usb' },
};
