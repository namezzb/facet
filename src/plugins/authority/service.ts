import { createHash, randomUUID, timingSafeEqual } from 'node:crypto';
import { promises as fs, renameSync } from 'node:fs';
import { join, resolve } from 'node:path';
import type { Authority, TaskProof, TaskInfo, LeaseGrant, ClaimResult } from '../../contracts/authority.js';
import { FacetError } from '../../contracts/errors.js';
import { DirectoryLock } from '../../shared/directory-lock.js';
import { serializeOnDir } from '../../shared/serialize.js';
import { LeaseStore } from './store.js';
import { LeaseAllocator } from './allocator.js';

interface Task extends TaskInfo { hash: string }
interface Ticket { id: string; task: string; expiresAt: number }
interface Viewer { target: string; task: string; expiresAt: number }
interface State {
  version: 1;
  tasks: Task[];
  tickets: Ticket[];
  viewers: Viewer[];
  store: ReturnType<LeaseStore['exportState']>;
  allocator: ReturnType<LeaseAllocator['exportState']>;
}
interface Transaction { state: State; store: LeaseStore; allocator: LeaseAllocator; lock: DirectoryLock }
const hash = (value: string) => createHash('sha256').update(value).digest('hex');
const info = ({ id, label, expiresAt }: Task): TaskInfo => ({ id, label, expiresAt });
function ttl(value: number, max = 300): number {
  if (!Number.isInteger(value) || value < 1 || value > max) throw new FacetError('E_AUTHORITY_ARGS', `TTL must be 1..${max} seconds`);
  return value;
}
function target(value: string): string {
  if (typeof value !== 'string' || !value.length || value.length > 1024) throw new FacetError('E_AUTHORITY_ARGS', 'Target must be a nonempty bounded string');
  return value;
}

/** Durable, host-local adapter around the migrated lease and FIFO allocation algorithms. */
export class AuthorityService implements Authority {
  private readonly root: string;
  private readonly pending = new Set<Promise<unknown>>();
  constructor(directory: string, private readonly signal: AbortSignal, private readonly now = () => Date.now()) { this.root = resolve(directory); }
  async close(): Promise<void> { await Promise.allSettled([...this.pending]); }
  private run<T>(action: (tx: Transaction) => Promise<T> | T): Promise<T> {
    const call = serializeOnDir(this.root, async () => {
      this.signal.throwIfAborted();
      const lock = new DirectoryLock(this.root);
      await lock.acquire(randomUUID(), 5000, this.signal);
      try {
        const store = new LeaseStore(this.now); const allocator = new LeaseAllocator(store, this.now);
        let state: State;
        try {
          const file = await fs.open(join(this.root, 'authority.json'), 'r');
          try {
            if ((await file.stat()).size > 4 * 1024 * 1024) throw new FacetError('E_AUTHORITY_STATE', 'Authority ledger exceeds budget');
            state = JSON.parse(await file.readFile('utf8')) as State;
          } finally { await file.close(); }
          if (state.version !== 1 || !Array.isArray(state.tasks) || !Array.isArray(state.tickets) || !Array.isArray(state.viewers)
            || !Array.isArray(state.store?.leases) || !Array.isArray(state.store.epochs) || !Array.isArray(state.allocator?.waiters)
            || !Array.isArray(state.allocator.grants) || !Array.isArray(state.allocator.unavailable)) throw new FacetError('E_AUTHORITY_STATE', 'Invalid authority ledger; refusing to reset ownership');
          store.importState(state.store); allocator.importState(state.allocator);
        } catch (error) {
          if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
          state = { version: 1, tasks: [], tickets: [], viewers: [], store: store.exportState(), allocator: allocator.exportState() };
        }
        const tx = { state, store, allocator, lock };
        this.expire(tx);
        const result = await action(tx);
        state.store = store.exportState(); state.allocator = allocator.exportState();
        const payload = JSON.stringify(state);
        if (Buffer.byteLength(payload) > 4 * 1024 * 1024) throw new FacetError('E_AUTHORITY_LIMIT', 'Authority ledger is full');
        const file = join(this.root, 'authority.json'); const temp = `${file}.${randomUUID()}.tmp`;
        try {
          await fs.writeFile(temp, payload, { flag: 'wx', mode: 0o600 });
          // Commit a completed operation even if a caller cancels after dispatch.
          lock.commit(() => renameSync(temp, file));
        } finally { await fs.rm(temp, { force: true }); }
        return result;
      } finally { await lock.release(); }
    });
    this.pending.add(call); void call.then(() => this.pending.delete(call), () => this.pending.delete(call));
    return call;
  }
  private expire(tx: Transaction): void {
    const now = this.now();
    const active = new Set(tx.state.tasks.filter(t => t.expiresAt > now).map(t => t.id));
    for (const ticket of tx.state.tickets) if (!active.has(ticket.task) || ticket.expiresAt <= now) tx.allocator.cancel(ticket.id);
    tx.state.tickets = tx.state.tickets.filter(t => active.has(t.task) && t.expiresAt > now);
    // No owner-string based cancellation after expiry: a pending grant must not revoke a newer fence.
    for (const [id, lease] of tx.store.exportState().leases) if (!active.has(lease.owner) || lease.expiresAt <= now) tx.store.revoke(id);
    tx.state.tasks = tx.state.tasks.filter(t => active.has(t.id));
    tx.state.viewers = tx.state.viewers.filter(v => active.has(v.task) && v.expiresAt > now);
    tx.allocator.sweep();
  }
  private authenticate(tx: Transaction, proof: TaskProof): Task {
    const task = tx.state.tasks.find(t => t.id === proof?.id);
    if (!task || typeof proof.token !== 'string' || proof.token.length > 256 || !timingSafeEqual(Buffer.from(task.hash, 'hex'), Buffer.from(hash(proof.token), 'hex'))) throw new FacetError('E_TASK_AUTH', 'Task is expired or its token is invalid');
    return task;
  }
  private valid(tx: Transaction, proof: TaskProof, lease: LeaseGrant): Task {
    const task = this.authenticate(tx, proof);
    if (lease.owner !== task.id || !tx.store.isFenceValid(lease.deviceId, lease.leaseId, lease.fenceEpoch)) throw new FacetError('E_FENCE_STALE', 'Lease is expired, released or belongs to another task');
    return task;
  }
  private leaseTtl(task: Task, seconds: number): number { return Math.min(ttl(seconds), Math.max(1, Math.ceil((task.expiresAt - this.now()) / 1000))); }
  createTask(label: string, ttlSeconds = 300) {
    if (typeof label !== 'string' || !label.trim() || label.length > 128) throw new FacetError('E_AUTHORITY_ARGS', 'Task label must be 1..128 characters');
    ttl(ttlSeconds, 3600);
    return this.run(({ state }) => {
      if (state.tasks.length >= 256) throw new FacetError('E_AUTHORITY_LIMIT', 'At most 256 tasks may be active');
      const token = randomUUID() + randomUUID();
      const task: Task = { id: randomUUID(), label, expiresAt: this.now() + ttlSeconds * 1000, hash: hash(token) };
      state.tasks.push(task); return { ...info(task), proof: { id: task.id, token } };
    });
  }
  renewTask(proof: TaskProof, ttlSeconds = 300) {
    ttl(ttlSeconds, 3600);
    return this.run(tx => { const task = this.authenticate(tx, proof); task.expiresAt = this.now() + ttlSeconds * 1000; return info(task); });
  }
  closeTask(proof: TaskProof) {
    return this.run(tx => {
      const task = this.authenticate(tx, proof); task.expiresAt = 0; this.expire(tx);
    });
  }
  claim(proof: TaskProof, targets: string[], options: { ttlSeconds?: number; waitSeconds?: number } = {}): Promise<ClaimResult> {
    if (!Array.isArray(targets) || targets.length < 1 || targets.length > 64 || new Set(targets).size !== targets.length) throw new FacetError('E_AUTHORITY_ARGS', 'Expected 1..64 unique target IDs');
    targets.forEach(target); const wait = ttl(options.waitSeconds ?? 60);
    return this.run(tx => {
      const task = this.authenticate(tx, proof);
      if (tx.state.tickets.length >= 128) throw new FacetError('E_AUTHORITY_LIMIT', 'At most 128 tickets may be active');
      if (tx.state.tickets.some(t => t.task === task.id)) throw new FacetError('E_TASK_QUEUED', 'Task already has a pending allocation ticket');
      const held = tx.store.exportState().leases.find(([, l]) => l.owner === task.id && targets.includes(l.deviceId));
      if (held) return { status: 'granted', lease: structuredClone(held[1]) };
      // sweep ran before request, so a fresh requester cannot jump an older eligible waiter.
      const result = tx.allocator.request(targets, task.id, this.leaseTtl(task, options.ttlSeconds ?? 30), task.id);
      if (result.status === 'queued') tx.state.tickets.push({ id: result.ticketId, task: task.id, expiresAt: Math.min(task.expiresAt, this.now() + wait * 1000) });
      return result;
    });
  }
  ticket(proof: TaskProof, id: string): Promise<ClaimResult | { status: 'expired' }> {
    return this.run(tx => {
      const task = this.authenticate(tx, proof);
      const ticket = tx.state.tickets.find(t => t.id === id && t.task === task.id);
      if (!ticket) return { status: 'expired' };
      const status = tx.allocator.ticketStatus(id);
      if (status.status === 'queued') return { ...status, ticketId: id };
      if (status.status === 'granted') {
        tx.state.tickets = tx.state.tickets.filter(t => t.id !== id);
        const lease = tx.allocator.claimTicket(id)!;
        return tx.store.isFenceValid(lease.deviceId, lease.leaseId, lease.fenceEpoch) ? { status: 'granted', lease } : { status: 'expired' };
      }
      return { status: 'expired' };
    });
  }
  cancel(proof: TaskProof, id: string) {
    return this.run(tx => {
      const task = this.authenticate(tx, proof);
      if (!tx.state.tickets.some(t => t.id === id && t.task === task.id)) throw new FacetError('E_TICKET_OWNER', 'Ticket does not belong to this task');
      tx.allocator.cancel(id); tx.state.tickets = tx.state.tickets.filter(t => t.id !== id);
    });
  }
  renew(proof: TaskProof, lease: LeaseGrant, ttlSeconds = 30) {
    return this.run(tx => {
      const task = this.valid(tx, proof, lease);
      tx.store.renew(lease.deviceId, task.id, this.leaseTtl(task, ttlSeconds), lease);
      return structuredClone(tx.store.exportState().leases.find(([id]) => id === lease.deviceId)![1]);
    });
  }
  release(proof: TaskProof, lease: LeaseGrant) {
    return this.run(tx => { const task = this.valid(tx, proof, lease); tx.allocator.release(lease.deviceId, task.id); });
  }
  status(id: string) {
    target(id);
    return this.run(tx => {
      const held = tx.store.status(id); const task = tx.state.tasks.find(t => t.id === held.owner);
      return {
        target: id, scope: 'host-directory' as const,
        holder: held.held && task ? { ...info(task), leaseExpiresAt: held.expiresAt!, fenceEpoch: held.fenceEpoch! } : null,
        queued: tx.allocator.exportState().waiters.filter(w => w.candidates.includes(id)).length,
        viewers: tx.state.viewers.filter(v => v.target === id).map(v => info(tx.state.tasks.find(t => t.id === v.task)!)),
      };
    });
  }
  view(proof: TaskProof, id: string, ttlSeconds = 30) {
    target(id); ttl(ttlSeconds);
    return this.run(tx => {
      const task = this.authenticate(tx, proof);
      tx.state.viewers = tx.state.viewers.filter(v => v.task !== task.id || v.target !== id);
      if (tx.state.viewers.length >= 1024) throw new FacetError('E_AUTHORITY_LIMIT', 'Viewer capacity reached');
      tx.state.viewers.push({ target: id, task: task.id, expiresAt: Math.min(task.expiresAt, this.now() + ttlSeconds * 1000) });
    });
  }
  unview(proof: TaskProof, id: string) { return this.run(tx => { const task = this.authenticate(tx, proof); tx.state.viewers = tx.state.viewers.filter(v => v.task !== task.id || v.target !== id); }); }
  guard<T>(proof: TaskProof, lease: LeaseGrant, operation: (current: LeaseGrant) => Promise<T>): Promise<T> {
    return this.run(tx => {
      const task = this.valid(tx, proof, lease); this.signal.throwIfAborted();
      const current = structuredClone(tx.store.exportState().leases.find(([id]) => id === lease.deviceId)![1]);
      current.expiresAt = Math.min(current.expiresAt, task.expiresAt);
      // No await between final fence validation and dispatch. Native/remote fencing is a separate capability.
      return tx.lock.commit(() => operation(current));
    });
  }
}
