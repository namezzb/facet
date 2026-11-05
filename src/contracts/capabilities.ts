import type { ServiceRef } from '../runtime/contracts.js';
import type { TaskProof, LeaseGrant } from './authority.js';
import type { ReadOptions } from './sdk.js';
import type { InputReceipt } from './input.js';
export interface CapabilityCall { task: TaskProof; lease: LeaseGrant; sessionId: string; requestId: string; capabilityId: string; method: string; payload: Record<string, unknown> }
export interface NativeCapabilities {
  list(options?: ReadOptions): Promise<unknown>;
  invoke(request: CapabilityCall, options?: ReadOptions): Promise<InputReceipt>;
}
export const nativeCapabilities: ServiceRef<NativeCapabilities> = { name: 'facet.sdk.capabilities' };
