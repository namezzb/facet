import type { ServiceRef } from '../runtime/contracts.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';

export type SdkMessage = { sessionId: string; receivedAt: string } & (
  | { kind: 'event'; name: string; data: unknown }
  | { kind: 'binary'; bytes: Uint8Array }
  | { kind: 'closed'; reason: string }
);
export interface SdkEvents {
  /** Local callbacks only, bounded consumers own buffering. Abort removes the subscription. */
  listen(listener: (message: SdkMessage) => void, lifetime: AbortSignal, filter?: { binary?: boolean; names?: readonly string[]; excludeNames?: readonly string[] }): void;
}
export const sdkEvents: ServiceRef<SdkEvents> = { name: 'facet.sdk.events' };
export interface MediaOptions { codec: 'jpeg' | 'h264'; fps?: number; quality?: number; maxSize?: number; bitrate?: number; keyframeInterval?: number }
export interface MediaRequest { task: TaskProof; lease: LeaseGrant; sessionId: string; durationMs: number; configuration: MediaOptions }
export interface MediaRunResult {
  state: 'completed' | 'not-dispatched' | 'unknown';
  sessionId: string;
  nativeSessionId?: string;
  codec?: string;
  backend?: string;
  startedAt: string;
  completedAt: string;
  stopAcknowledged: boolean;
  error?: { code: string; message: string };
  warnings: string[];
}
export interface SdkMedia {
  /** One lease-bound resource transaction. The callback is local; it must not block. */
  capture(request: MediaRequest, listener: (message: SdkMessage) => void, options?: ReadOptions): Promise<MediaRunResult>;
}
export const sdkMedia: ServiceRef<SdkMedia> = { name: 'facet.sdk.media' };

export interface RecentEvents {
  recent(options?: { after?: number; names?: string[]; limit?: number }): {
    sessionId: string; cursor: number; dropped: number; events: Array<{ sequence: number; receivedAt: string; name: string; data: unknown }>;
  };
}
export const recentEvents: ServiceRef<RecentEvents> = { name: 'facet.events.recent' };
