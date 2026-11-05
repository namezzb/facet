import type { ServiceRef } from '../runtime/contracts.js';
import type { Action, ActionOutcome } from './actions.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { Selector } from './query.js';
import type { ReadOptions } from './sdk.js';

export type ReplayStep =
  | { kind: 'action'; selector: Selector; action: Action }
  | { kind: 'wait'; selector: Selector; condition: 'present' | 'absent' | 'focused' }
  | { kind: 'assert'; selector: Selector; count: number }
  | { kind: 'snapshot'; title?: string };
export interface ReplayScript { schema: 'facet.replay.v1'; steps: ReplayStep[] }
export interface ReplayRequest { requestId: string; task: TaskProof; lease: LeaseGrant; sessionId: string; script: ReplayScript }
export interface ReplayResult {
  requestId: string; state: 'completed' | 'stopped' | 'unknown'; startedAt: string; completedAt: string;
  steps: Array<{ index: number; kind: ReplayStep['kind']; state: 'passed' | 'acknowledged' | 'verified' | 'failed' | 'unknown' | 'skipped'; durationMs: number; outcome?: ActionOutcome; snapshotId?: string; evidenceId?: string; count?: number; error?: string }>;
  error?: string;
}
export interface Replay { run(request: ReplayRequest, options?: ReadOptions): Promise<ReplayResult> }
export const replay: ServiceRef<Replay> = { name: 'facet.replay' };
