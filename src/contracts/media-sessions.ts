import type { ServiceRef } from '../runtime/contracts.js';
import type { MediaRequest, MediaRunResult } from './streams.js';
import type { CapturedMediaFrame } from './media.js';

export interface MediaSessionSummary {
  id: string; state: 'running' | 'completed' | 'stopped' | 'failed'; sessionId: string;
  startedAt: string; completedAt?: string; cursor: number; retainedFrames: number; retainedBytes: number;
  dropped: number; invalid: number; events: number; result?: MediaRunResult; error?: string;
}
export interface MediaSessions {
  start(request: MediaRequest & { maxFrames?: number; maxBytes?: number }): Promise<MediaSessionSummary>;
  poll(id: string, options?: { after?: number; limit?: number; includeData?: boolean }): Promise<{ summary: MediaSessionSummary; cursor: number; frames: Array<Omit<CapturedMediaFrame, 'bytes'> & { cursor: number; bytes: number; base64?: string }>; events: Array<{ cursor: number; receivedAt: string; name: string; data: unknown }> }>;
  stop(id: string): Promise<MediaSessionSummary>;
  list(): MediaSessionSummary[];
}
export const mediaSessions: ServiceRef<MediaSessions> = { name: 'facet.media.sessions' };
