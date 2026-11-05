// Migrated from server/lease/store.ts; algorithms retained, transport and gateway composition removed.
import { randomUUID } from 'node:crypto';

export interface Lease {
  deviceId: string;
  owner: string;
  leaseId: string;
  fenceEpoch: number;
  acquiredAt: number;
  expiresAt: number;
  claimOwner?: string | undefined;
}

export type AcquireResult =
  | { ok: true; lease: Lease }
  | { ok: false; heldBy: string; expiresAt: number };

export type AllocateResult =
  | { ok: true; lease: Lease }
  | { ok: false; reason: 'none-available' };

export class LeaseStore {
  private readonly leases = new Map<string, Lease>();
  private readonly epochs = new Map<string, number>();

  constructor(
    private readonly now: () => number = () => Date.now(),
    private readonly idGen: () => string = () => randomUUID(),
  ) {}

  exportState() { return structuredClone({ leases: [...this.leases], epochs: [...this.epochs] }); }
  importState(state: ReturnType<LeaseStore['exportState']>) {
    this.leases.clear(); this.epochs.clear();
    for (const [key, value] of state.leases) this.leases.set(key, value);
    for (const [key, value] of state.epochs) this.epochs.set(key, value);
  }

  private nextEpoch(deviceId: string): number {
    const next = (this.epochs.get(deviceId) ?? 0) + 1;
    this.epochs.set(deviceId, next);
    return next;
  }

  acquire(deviceId: string, owner: string, ttlSeconds: number, claimOwner?: string): AcquireResult {
    const now = this.now();
    const current = this.leases.get(deviceId);
    if (current && current.expiresAt > now && current.owner !== owner) {
      return { ok: false, heldBy: current.owner, expiresAt: current.expiresAt };
    }
    const sameHolder = current?.owner === owner && current.expiresAt > now;
    const lease: Lease = {
      deviceId,
      owner,
      leaseId: sameHolder ? current!.leaseId : this.idGen(),
      fenceEpoch: sameHolder ? current!.fenceEpoch : this.nextEpoch(deviceId),
      acquiredAt: sameHolder ? current!.acquiredAt : now,
      expiresAt: now + Math.max(1, ttlSeconds) * 1000,
      ...(claimOwner ? { claimOwner } : {}),
    };
    this.leases.set(deviceId, lease);
    return { ok: true, lease };
  }

  revokeIfClaimBound(deviceId: string): boolean {
    const lease = this.leases.get(deviceId);
    if (!lease?.claimOwner) return false;
    this.leases.delete(deviceId);
    this.nextEpoch(deviceId); // 推进 epoch：旧 fence 立即失效
    return true;
  }

  revokeByClaimOwner(claimOwner: string): string[] {
    const hit: string[] = [];
    for (const [deviceId, lease] of this.leases) {
      if (lease.claimOwner !== claimOwner) continue;
      hit.push(deviceId);
      this.leases.delete(deviceId);
      this.nextEpoch(deviceId); // 推进 epoch：旧 fence 立即失效，在途动作被拒
    }
    return hit;
  }

  acquireFirstAvailable(
    candidates: readonly string[],
    owner: string,
    ttlSeconds: number,
    claimOwner?: string,
  ): AllocateResult {
    const now = this.now();
    for (const deviceId of candidates) {
      const current = this.leases.get(deviceId);
      if (!current || current.expiresAt <= now) {
        const r = this.acquire(deviceId, owner, ttlSeconds, claimOwner);
        if (r.ok) return { ok: true, lease: r.lease };
      }
    }
    return { ok: false, reason: 'none-available' };
  }

  renew(deviceId: string, owner: string, ttlSeconds: number, fence?: { leaseId: string; fenceEpoch: number }): boolean {
    const current = this.leases.get(deviceId);
    if (!current || current.owner !== owner || current.expiresAt <= this.now()) return false;
    if (fence && (current.leaseId !== fence.leaseId || current.fenceEpoch !== fence.fenceEpoch)) return false;
    current.expiresAt = this.now() + Math.max(1, ttlSeconds) * 1000;
    return true;
  }

  release(deviceId: string, owner: string): boolean {
    const current = this.leases.get(deviceId);
    if (current && current.owner === owner) {
      this.leases.delete(deviceId);
      return true;
    }
    return false;
  }

  revoke(deviceId: string): string | null {
    const current = this.leases.get(deviceId);
    if (!current) return null;
    this.leases.delete(deviceId);
    return current.owner;
  }

  isFenceValid(deviceId: string, leaseId: string, fenceEpoch: number): boolean {
    const current = this.leases.get(deviceId);
    return (
      !!current &&
      current.expiresAt > this.now() &&
      current.leaseId === leaseId &&
      current.fenceEpoch === fenceEpoch
    );
  }

  status(deviceId: string): { held: boolean; owner?: string; expiresAt?: number; leaseId?: string; fenceEpoch?: number } {
    const current = this.leases.get(deviceId);
    if (current && current.expiresAt > this.now()) {
      return { held: true, owner: current.owner, expiresAt: current.expiresAt, leaseId: current.leaseId, fenceEpoch: current.fenceEpoch };
    }
    return { held: false };
  }
}
