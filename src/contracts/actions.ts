import type { ServiceRef } from '../runtime/contracts.js';
import type { InputReceipt } from './input.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';
import type { Selector } from './query.js';
import type { Observation } from './observation.js';

export type Action = { kind: 'tap' | 'doubleTap' | 'clear' } | { kind: 'longPress'; durationMs?: number }
  | { kind: 'fill'; text: string } | { kind: 'key'; key: 'backspace' | 'enter' }
  | { kind: 'swipe'; direction: 'up' | 'down' | 'left' | 'right'; distance: string; durationMs?: number };
export interface ActionRequest { requestId: string; task: TaskProof; lease: LeaseGrant; sessionId: string; selector: Selector; action: Action }
export interface ActionabilityEvidence {
  check: 'unique' | 'visible' | 'stable' | 'receivesEvents' | 'enabled' | 'editable' | 'focused' | 'cleared' | 'dispatch';
  status: 'passed' | 'failed' | 'unsupported' | 'skipped';
  detail?: string;
  captures?: number;
  snapshotId?: string;
}
export interface ActionOutcome {
  requestId: string;
  state: 'not-dispatched' | 'acknowledged' | 'verified' | 'partial' | 'unknown';
  steps: InputReceipt[];
  actionability: ActionabilityEvidence[];
  beforeSnapshotId?: string;
  afterSnapshotId?: string;
  error?: { code: string; message: string };
}
export interface Actions {
  perform(request: ActionRequest, options?: ReadOptions): Promise<ActionOutcome>;
  wait(selector: Selector, condition: 'present' | 'absent' | 'focused', options?: ReadOptions & { sessionId?: string }): Promise<Observation>;
}
export const actions: ServiceRef<Actions> = { name: 'facet.actions' };
