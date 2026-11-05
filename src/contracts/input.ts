import type { ServiceRef } from '../runtime/contracts.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';

export type InputCommand =
  | { kind: 'tap' | 'doubleTap'; x: number; y: number }
  | { kind: 'longPress'; x: number; y: number; durationMs: number }
  | { kind: 'swipe'; fromX: number; fromY: number; toX: number; toY: number; durationMs: number }
  | { kind: 'text'; text: string }
  | { kind: 'key'; key: 'backspace' | 'enter' }
  | { kind: 'dismissKeyboard' };
export interface InputRequest {
  task: TaskProof;
  lease: LeaseGrant;
  sessionId: string;
  command: InputCommand;
  /** Mandatory native identity except for the global dismissKeyboard operation. */
  expectedRuntimeId?: string;
}
export interface InputReceipt {
  state: 'acknowledged' | 'rejected' | 'not-dispatched' | 'unknown';
  sessionId: string;
  startedAt: string;
  completedAt: string;
  backend?: string;
  response?: Record<string, unknown>;
  error?: { code: string; message: string };
  warnings?: string[];
}
export interface SdkInput { send(request: InputRequest, options?: ReadOptions): Promise<InputReceipt> }
export const sdkInput: ServiceRef<SdkInput> = { name: 'facet.sdk.input' };
