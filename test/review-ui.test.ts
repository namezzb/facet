import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { profile } from '../src/profiles.js';
import { evidence } from '../src/contracts/evidence.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });
function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', frame: { x: 10, y: 20, width: 80, height: 30 }, subitems: [] },
  ] }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}
async function start() {
  const directory = await mkdtemp(join(tmpdir(), 'facet-review-ui-')); roots.push(directory);
  let url = '';
  const runtime = new Runtime('offline-review', profile('offline-review', {
    port: 0, instanceId: 'review-ui-test', shutdownToken: 'test-secret', directory,
    onReady(value) { url = value; }, onStop() {}, readExample() { return null; },
  }));
  hosts.push(runtime); await runtime.start();
  return { url, runtime, store: runtime.service(evidence)! };
}
const post = async (url: string, path: string, body: unknown, headers: Record<string, string> = { 'Content-Type': 'application/json' }) =>
  await (await fetch(`${url}${path}`, { method: 'POST', headers, body: JSON.stringify(body) })).json() as Record<string, any>;
const statusOf = (url: string, path: string, body: unknown, headers?: Record<string, string>) =>
  fetch(`${url}${path}`, { method: 'POST', headers: headers ?? { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }).then(response => response.status);

it('serves the review page with agent tools and the trusted human verify entry', async () => {
  const { url, store } = await start();
  expect(await (await fetch(url)).text()).toContain('走查');
  expect(await (await fetch(`${url}/review.js`)).text()).toContain('facet_review_list');
  expect(await (await fetch(`${url}/review.css`)).text()).toContain('stage');
  const saved = await store.save(snapshot('before'));
  const after = await store.save(snapshot('after'));

  const create = await post(url, '/api/tools/facet_review_create', { requestId: 'ui-1', evidenceId: saved.id, text: '按钮文字与设计稿不符', type: 'bug', shape: { kind: 'rect', rect: { x: 10, y: 20, w: 80, h: 30 } } });
  expect(create.ok).toBe(true); if (!create.ok) throw new Error(create.error.message);
  const record = create.data as { id: string; revision: number; status: string };
  expect(record.status).toBe('open');

  // Agent 工具入口固定 agent：verified 被拒绝。
  const agentVerify = await post(url, '/api/tools/facet_review_change', { id: record.id, revision: record.revision, change: { kind: 'status', status: 'verified' } });
  expect(agentVerify).toMatchObject({ ok: false, error: { code: 'E_REVIEW_ACTOR' } });

  // 受信人工入口以 user 身份记录复核，关联真实存在的证据。
  const verified = await post(url, '/api/review-verify', { id: record.id, revision: record.revision, note: 'Reviewer checked both snapshots', evidenceId: after.id });
  expect(verified.status).toBe('verified');
  expect(verified.verifications[0]).toMatchObject({ method: 'user-confirmed', actor: 'user', evidenceId: after.id });
  expect(verified.history.at(-1)).toMatchObject({ to: 'verified', actor: 'user' });

  // 覆盖层工具可达；错误的复核参数被拒绝；跨源请求一律 403。
  const overlay = await post(url, '/api/tools/facet_review_overlay', { evidenceId: saved.id });
  expect(overlay.ok).toBe(true);
  expect((await post(url, '/api/review-verify', { id: record.id })).error).toBe('Expected id, evidenceId, revision and optional note');
  expect(await statusOf(url, '/api/review-verify', { id: record.id, revision: record.revision, evidenceId: after.id }, { 'Content-Type': 'application/json', Origin: 'https://other.example' })).toBe(403);
}, 10000);

it('keeps the review page absent from other assemblies', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-review-ui-')); roots.push(directory);
  let url = '';
  const runtime = new Runtime('device-inspector', profile('device-inspector', {
    port: 0, instanceId: 'device-test', shutdownToken: 'test-secret', directory,
    onReady(value) { url = value; }, onStop() {}, readExample() { return null; },
  }));
  hosts.push(runtime); await runtime.start();
  expect(await (await fetch(url)).text()).toContain('设备检查器');
  expect(await statusOf(url, '/api/review-verify', { id: 'x', revision: 1, evidenceId: 'y' })).toBe(404);
}, 10000);
