// Migrated from server/lease/allocator.ts; algorithms retained, transport and gateway composition removed.
import { randomUUID } from 'node:crypto';
import type { Lease, LeaseStore } from './store.js';

export interface LeaseWaiter {
  ticketId: string;
  owner: string;
  candidates: readonly string[];
  ttlSeconds: number;
  enqueuedAt: number;
  claimOwner?: string | undefined;
}

export type LeaseRequestResult =
  | { status: 'granted'; lease: Lease }
  | { status: 'queued'; ticketId: string; position: number };

export interface Grant {
  ticketId: string;
  lease: Lease;
}

export type TicketStatus =
  | { status: 'granted'; lease: Lease }
  | { status: 'queued'; position: number }
  | { status: 'unknown' };

export class LeaseAllocator {
  private readonly waiters: LeaseWaiter[] = [];
  private readonly pendingGrants = new Map<string, Lease>();
  private readonly unavailable = new Set<string>();

  private claimedByOther: (deviceId: string, claimOwner?: string) => boolean = () => false;

  constructor(
    private readonly store: LeaseStore,
    private readonly now: () => number = () => Date.now(),
    private readonly idGen: () => string = () => randomUUID(),
  ) {}

  exportState() { return structuredClone({ waiters: this.waiters, grants: [...this.pendingGrants], unavailable: [...this.unavailable] }); }
  importState(state: ReturnType<LeaseAllocator['exportState']>) {
    this.waiters.splice(0, this.waiters.length, ...state.waiters);
    this.pendingGrants.clear(); this.unavailable.clear();
    for (const [key, value] of state.grants) this.pendingGrants.set(key, value);
    for (const key of state.unavailable) this.unavailable.add(key);
  }

  setClaimGuard(fn: (deviceId: string, claimOwner?: string) => boolean): void {
    this.claimedByOther = fn;
  }
  acquire(deviceId: string, owner: string, ttlSeconds: number, claimOwner?: string) {
    this.unavailable.delete(deviceId);
    return this.store.acquire(deviceId, owner, ttlSeconds, claimOwner);
  }

  claimOwnerReleased(claimOwner: string): { revoked: string[]; grants: Grant[] } {
    const revoked = this.store.revokeByClaimOwner(claimOwner);
    return { revoked, grants: revoked.length > 0 ? this.promote() : [] };
  }

  claimReleasedOn(deviceId: string): Grant[] {
    this.unavailable.delete(deviceId);
    return this.store.revokeIfClaimBound(deviceId) ? this.promote() : [];
  }

  lockRevoked(deviceId: string): string | null {
    this.unavailable.add(deviceId);
    return this.store.revoke(deviceId);
  }

  lockCleared(deviceId: string): Grant[] {
    this.unavailable.delete(deviceId);
    return this.promote();
  }

  private availableCandidates(candidates: readonly string[], claimOwner?: string): string[] {
    return candidates.filter((c) => !this.unavailable.has(c) && !this.claimedByOther(c, claimOwner));
  }

  renew(deviceId: string, owner: string, ttlSeconds: number, fence?: { leaseId: string; fenceEpoch: number }): boolean {
    return this.store.renew(deviceId, owner, ttlSeconds, fence);
  }

  status(deviceId: string) {
    return this.store.status(deviceId);
  }

  isFenceValid(deviceId: string, leaseId: string, fenceEpoch: number): boolean {
    return this.store.isFenceValid(deviceId, leaseId, fenceEpoch);
  }

  claimTicket(ticketId: string): Lease | null {
    const lease = this.pendingGrants.get(ticketId);
    if (!lease) return null;
    this.pendingGrants.delete(ticketId);
    return lease;
  }

  ticketStatus(ticketId: string): TicketStatus {
    const lease = this.pendingGrants.get(ticketId);
    if (lease) return { status: 'granted', lease };
    const pos = this.position(ticketId);
    return pos > 0 ? { status: 'queued', position: pos } : { status: 'unknown' };
  }

  request(candidates: readonly string[], owner: string, ttlSeconds: number, claimOwner?: string): LeaseRequestResult {
    const r = this.store.acquireFirstAvailable(
      this.availableCandidates(candidates, claimOwner), owner, ttlSeconds, claimOwner);
    if (r.ok) return { status: 'granted', lease: r.lease };
    const ticketId = this.idGen();
    this.waiters.push({
      ticketId, owner, candidates: [...candidates], ttlSeconds, enqueuedAt: this.now(),
      ...(claimOwner ? { claimOwner } : {}),
    });
    return { status: 'queued', ticketId, position: this.waiters.length };
  }

  cancel(ticketId: string): boolean {
    const i = this.waiters.findIndex((w) => w.ticketId === ticketId);
    if (i >= 0) {
      this.waiters.splice(i, 1);
      return true;
    }
    const granted = this.pendingGrants.get(ticketId);
    if (granted) {
      this.pendingGrants.delete(ticketId);
      if (this.store.isFenceValid(granted.deviceId, granted.leaseId, granted.fenceEpoch)) this.store.release(granted.deviceId, granted.owner);
      this.promote(); // 腾出的设备让后续 waiter 顶上
      return true;
    }
    return false;
  }

  release(deviceId: string, owner: string): { released: boolean; promoted: Grant[] } {
    const released = this.store.release(deviceId, owner);
    return { released, promoted: released ? this.promote() : [] };
  }

  revoke(deviceId: string): { revokedOwner: string | null; promoted: Grant[] } {
    const revokedOwner = this.store.revoke(deviceId);
    return { revokedOwner, promoted: revokedOwner ? this.promote() : [] };
  }

  sweep(): { promoted: Grant[] } {
    return { promoted: this.promote() };
  }

  queueDepth(): number {
    return this.waiters.length;
  }

  position(ticketId: string): number {
    const i = this.waiters.findIndex((w) => w.ticketId === ticketId);
    return i < 0 ? -1 : i + 1;
  }

  private promote(): Grant[] {
    const granted: Grant[] = [];
    let progressed = true;
    while (progressed) {
      progressed = false;
      for (let i = 0; i < this.waiters.length; i++) {
        const w = this.waiters[i]!;
        const r = this.store.acquireFirstAvailable(
          this.availableCandidates(w.candidates, w.claimOwner), w.owner, w.ttlSeconds, w.claimOwner);
        if (r.ok) {
          granted.push({ ticketId: w.ticketId, lease: r.lease });
          this.pendingGrants.set(w.ticketId, r.lease); // 待排队方长轮询认领
          this.waiters.splice(i, 1);
          progressed = true;
          break; // 重启扫描,保持 FIFO 顺序
        }
      }
    }
    return granted;
  }
}
