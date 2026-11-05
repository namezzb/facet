import type { ServiceRef } from '../runtime/contracts.js';
import type { ReadOptions } from './sdk.js';
import type { EvidenceSummary } from './evidence.js';

export interface RecordedInteraction {
  receivedAtMs: number;
  sourceTsMs?: number;
  origin: 'sdk';
  interaction: { kind: string; point?: { x: number; y: number }; direction?: string; distance?: number; text?: string; key?: string; [key: string]: unknown };
  /** A native hit target can suggest a selector, but it is never an execution authorization. */
  selector?: Record<string, unknown>;
}
export interface RecordingDocument {
  schema: 'facet.recording.v1'; sessionId: string; startedAtMs: number; completedAtMs: number;
  clock: 'host-receive'; state: 'completed' | 'interrupted'; steps: RecordedInteraction[]; dropped: number; invalid: number;
  snapshotId: string; snapshotCompletedAt: string;
  coverage: 'received-sdk-events-only'; error?: string;
}
export interface RecordingCapture {
  capture(request: { durationMs: number; limit?: number; title?: string }, options?: ReadOptions): Promise<{
    sessionId: string; state: RecordingDocument['state']; steps: number; dropped: number; invalid: number; evidence: EvidenceSummary | null; error?: string; archiveError?: string;
  }>;
}
export const recordingCapture: ServiceRef<RecordingCapture> = { name: 'facet.recording.capture' };
export interface RecordingAnalysis {
  timeline(id: string, atMs?: number): Promise<unknown>;
  replayCandidate(id: string): Promise<unknown>;
}
export const recordingAnalysis: ServiceRef<RecordingAnalysis> = { name: 'facet.recording.analysis' };
