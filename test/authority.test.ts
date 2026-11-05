import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { AuthorityService } from '../src/plugins/authority/service.js';
import { LeaseStore } from '../src/plugins/authority/store.js';
import { LeaseAllocator } from '../src/plugins/authority/allocator.js';

it('retains fences across restarts, authenticates task ownership and revokes all task resources', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-authority-')); let now = Date.now();
  const service = () => new AuthorityService(directory, new AbortController().signal, () => now);
  try {
    const first = service(); const a = await first.createTask('same label'); const b = await first.createTask('same label');
    const grant = await first.claim(a.proof, ['device']); if (grant.status !== 'granted') throw new Error('Expected grant');
    await first.view(b.proof, 'device');
    await expect(first.release(b.proof, grant.lease)).rejects.toThrow('another task');
    await expect(first.renewTask({ id: a.id, token: b.proof.token })).rejects.toThrow('invalid');
    const waiting = await first.claim(b.proof, ['device']); if (waiting.status !== 'queued') throw new Error('Expected queue');
    await first.close(); const second = service();
    expect((await second.status('device')).holder?.id).toBe(a.id);
    await second.closeTask(a.proof);
    const promoted = await second.ticket(b.proof, waiting.ticketId); if (promoted.status !== 'granted') throw new Error('Expected promotion');
    expect(promoted.lease.fenceEpoch).toBeGreaterThan(grant.lease.fenceEpoch);
    await expect(second.guard(a.proof, grant.lease, async () => 'never')).rejects.toThrow();
    await second.release(b.proof, promoted.lease);
    const fresh = await second.claim(b.proof, ['device'], { ttlSeconds: 1 }); if (fresh.status !== 'granted') throw new Error('Expected grant');
    await expect(second.release(b.proof, promoted.lease)).rejects.toThrow('expired');
    now += 1001;
    await expect(second.guard(b.proof, fresh.lease, async () => 'never')).rejects.toThrow('expired');
    await second.closeTask(b.proof); expect(await second.status('device')).toMatchObject({ holder: null, viewers: [], queued: 0 });
    await second.close();
  } finally { await rm(directory, { recursive: true, force: true }); }
});

it('does not let cancellation of an expired uncollected grant release a newer grant to the same task', () => {
  let now = 1000; const store = new LeaseStore(() => now); const allocator = new LeaseAllocator(store, () => now);
  allocator.acquire('device', 'first', 1);
  const ticket = allocator.request(['device'], 'second', 1); if (ticket.status !== 'queued') throw new Error('Expected queue');
  allocator.release('device', 'first'); now += 1001;
  const newer = allocator.acquire('device', 'second', 30); if (!newer.ok) throw new Error('Expected lease');
  allocator.cancel(ticket.ticketId);
  expect(store.isFenceValid('device', newer.lease.leaseId, newer.lease.fenceEpoch)).toBe(true);
});
