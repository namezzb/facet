import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence } from '../src/contracts/evidence.js';
import { reviews, type ReviewRecord } from '../src/contracts/reviews.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';
import { zipAsync, unzipAsync } from '../src/shared/zip.js';
const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });
async function host(directory?: string) {
  const root = directory ?? await mkdtemp(join(tmpdir(), 'facet-reviews-')); if (!directory) roots.push(root);
  const runtime = new Runtime('review-fixture', agentProfile({ directory: root })); hosts.push(runtime); await runtime.start();
  return { root, runtime, service: runtime.service(reviews)!, store: runtime.service(evidence)!, tools: runtime.service(toolCatalog)! };
}
function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', frame: { x: 10, y: 20, width: 80, height: 30 }, subitems: [] },
  ] }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 3 } });
}

it('keeps review state through competing writers, evidence export and offline reimport', async () => {
  const a = await host(); const b = await host(a.root);
  const saved = await a.store.save(snapshot('before'));
  const fresh = await a.store.save(snapshot('after'));
  const draft = { requestId: 'review-1', evidenceId: saved.id, text: 'Spacing mismatch', shape: { kind: 'rect', rect: { x: 10, y: 20, w: 80, h: 30 } }, measurements: [{ id: 'width', axis: 'x', from: { kind: 'node-edge', ref: 'before/n1', edge: 'left' }, to: { kind: 'node-edge', ref: 'before/n1', edge: 'right' } }] };
  // Use observed refs rather than relying on a normalizer's ref numbering.
  draft.measurements[0]!.from.ref = draft.measurements[0]!.to.ref = snapshot('before').nodes[1]!.ref;
  const created = await a.tools.invoke('facet_review_create', draft);
  expect(created.ok).toBe(true); if (!created.ok) throw new Error(created.error.message);
  let row = created.data as ReviewRecord;
  expect(row.bindings.nodes[0]?.testId).toBe('save'); expect(row.measurements[0]?.valueLogical).toBe(80);
  expect((await a.store.load(saved.id)).summary.pinned).toBe(true);
  expect(await b.tools.invoke('facet_review_create', draft)).toMatchObject({ ok: true, data: { id: row.id, revision: 1 } });
  row = await a.service.change(row.id, row.revision, { kind: 'comment', text: 'Observed on the initial evidence' }, 'agent');
  await expect(b.service.change(row.id, 1, { kind: 'comment', text: 'stale writer' }, 'agent')).rejects.toMatchObject({ code: 'E_REVIEW_CONFLICT' });
  expect((await b.service.get(row.id)).comments).toHaveLength(1);
  const terminal = { kind: 'status' as const, status: 'verified' as const, verification: { evidenceId: fresh.id, outcome: 'passed' as const, method: 'user-confirmed' as const, note: 'Reviewer compared both snapshots' } };
  expect(await a.tools.invoke('facet_review_change', { id: row.id, revision: row.revision, change: terminal })).toMatchObject({ ok: false, error: { code: 'E_REVIEW_ACTOR' } });
  row = await a.service.change(row.id, row.revision, { kind: 'status', status: 'fixed-pending-review', execution: 'failed', stale: true, note: 'Ready for independent verification' }, 'agent');
  row = await a.service.change(row.id, row.revision, terminal, 'user');
  expect(row).toMatchObject({ status: 'verified', execution: 'failed', stale: true });
  expect(row.history.map(h => h.to)).toEqual(['fixed-pending-review', 'verified']);
  row = await a.service.change(row.id, row.revision, { kind: 'edit', shape: { kind: 'text', point: { x: 20, y: 30 }, text: '<script>alert(1)</script>' } }, 'agent');
  expect((await a.service.overlay(saved.id)).svg).toContain('&lt;script&gt;');
  const bundle = await a.service.export([row.id]);
  await a.runtime.stop(); await b.runtime.stop();
  const c = await host();
  const result = await c.service.import(bundle); expect(result.imported).toHaveLength(1);
  const imported = result.imported[0]!;
  expect(imported).toMatchObject({ provenance: 'imported', status: 'verified', origin: row.origin, comments: row.comments, history: row.history });
  expect(imported.id).not.toBe(row.id); expect(imported.evidenceId).not.toBe(row.evidenceId);
  expect((await c.store.load(imported.verifications[0]!.evidenceId)).snapshot.id).toBe('after');
  expect((await c.store.load(imported.evidenceId)).summary.pinned).toBe(true);
  await c.service.change(imported.id, imported.revision, { kind: 'comment', text: 'Local note after import' }, 'agent');
  expect(await c.service.import(bundle)).toMatchObject({ imported: [], skipped: [row.id] });
  expect((await c.service.get(imported.id)).comments).toHaveLength(2);
  expect(await c.store.list()).toHaveLength(2);
  await c.store.remove(imported.evidenceId);
  expect((await c.service.list())[0]?.evidenceMissing).toBe(true);
}, 10000);


it('rejects unsafe bundles and leaves a corrupt store untouched', async () => {
  const a = await host();
  await expect(a.service.import(await zipAsync({ '../escape': new Uint8Array([1]) }))).rejects.toThrow('archive entry');
  const saved = await a.store.save(snapshot('before'));
  const row = await a.service.create({ requestId: 'bounded', evidenceId: saved.id, text: 'Check target', shape: { kind: 'pin', point: { x: 20, y: 30 } } }, 'agent');
  const files = await unzipAsync(await a.service.export([row.id]));
  files[`evidence/${saved.id}.zip`] = new Uint8Array([1, 2, 3]);
  await expect(a.service.import(await zipAsync(files))).rejects.toThrow('digest');
  expect((await a.service.list())).toHaveLength(1);
  const path = join(a.root, 'reviews', 'reviews.json');
  await writeFile(path, '{broken');
  await expect(a.service.list()).rejects.toThrow();
  expect(await readFile(path, 'utf8')).toBe('{broken');
});
