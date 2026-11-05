import type { ServiceRef } from '../runtime/contracts.js';
import type { SdkIdentity } from './sdk.js';

/** SDK-reported identity scope. App-scoped IDs and platform transport aliases need an explicit binding. */
export const authorityTarget = (identity: SdkIdentity): string => JSON.stringify([identity.deviceType, identity.stableDeviceId]);
export interface TaskProof { id: string; token: string }
export interface TaskInfo { id: string; label: string; expiresAt: number }
export interface LeaseGrant {
  deviceId: string;
  owner: string;
  leaseId: string;
  fenceEpoch: number;
  acquiredAt: number;
  expiresAt: number;
}
export type ClaimResult = { status: 'granted'; lease: LeaseGrant } | { status: 'queued'; ticketId: string; position: number };
export interface Authority {
  createTask(label: string, ttlSeconds?: number): Promise<TaskInfo & { proof: TaskProof }>;
  renewTask(task: TaskProof, ttlSeconds?: number): Promise<TaskInfo>;
  closeTask(task: TaskProof): Promise<void>;
  claim(task: TaskProof, targets: string[], options?: { ttlSeconds?: number; waitSeconds?: number }): Promise<ClaimResult>;
  ticket(task: TaskProof, ticketId: string): Promise<ClaimResult | { status: 'expired' }>;
  cancel(task: TaskProof, ticketId: string): Promise<void>;
  renew(task: TaskProof, lease: LeaseGrant, ttlSeconds?: number): Promise<LeaseGrant>;
  release(task: TaskProof, lease: LeaseGrant): Promise<void>;
  status(target: string): Promise<{ target: string; scope: 'host-directory'; holder: (TaskInfo & { leaseExpiresAt: number; fenceEpoch: number }) | null; queued: number; viewers: TaskInfo[] }>;
  view(task: TaskProof, target: string, ttlSeconds?: number): Promise<void>;
  unview(task: TaskProof, target: string): Promise<void>;
  /** Local dispatch boundary. Holds arbitration while one bounded operation runs; no automatic retries. */
  guard<T>(task: TaskProof, lease: LeaseGrant, operation: (current: LeaseGrant) => Promise<T>): Promise<T>;
}
export const authority: ServiceRef<Authority> = { name: 'facet.authority' };
