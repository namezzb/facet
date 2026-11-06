import type { ServiceRef } from '../runtime/contracts.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';
import type { InputReceipt } from './input.js';

export type DebugFeature = 'watcher' | 'popupShield';
export type DebugOperation =
  | { kind: 'configure'; feature: DebugFeature; config: Record<string, unknown>; ttlMs: number }
  | { kind: 'release'; feature: DebugFeature }
  | { kind: 'handleWatcher' }
  | { kind: 'designMode'; enabled: boolean; ttlMs: number }
  | { kind: 'windowSecureBypass'; enabled: boolean; ttlMs: number }
  | { kind: 'touchVisualizer'; config: Record<string, unknown>; ttlMs: number }
  | { kind: 'consoleCapture'; enabled: boolean; ttlMs: number };
export interface DebugRequest { task: TaskProof; lease: LeaseGrant; sessionId: string; operation: DebugOperation }
export interface DebugControl {
  status(options?: ReadOptions): Promise<{ sessionId: string; methods: string[]; leases: unknown; warnings: string[] }>;
  control(request: DebugRequest, options?: ReadOptions): Promise<InputReceipt>;
}
export const debugControl: ServiceRef<DebugControl> = { name: 'facet.debug.control' };
