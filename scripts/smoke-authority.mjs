import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { parseArgs, promisify } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';
import { Runtime } from '../dist/runtime/host.js';
import { sdkPlugin } from '../dist/plugins/sdk-ws/index.js';
import { authorityPlugin } from '../dist/plugins/authority/index.js';
import { sdkConnection } from '../dist/contracts/sdk.js';
import { authority, authorityTarget } from '../dist/contracts/authority.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Pass --url SDK_URL --app EXPECTED_APP_ID');
await mkdir('.run', { recursive: true }); const directory = await mkdtemp(resolve('.run/authority-smoke-'));
const run = promisify(execFile); let processes = 0;
const cli = async (name, input) => {
  const { stdout, stderr } = await run(process.execPath, [resolve('dist/cli.js'), '--control', '--authority-dir', directory, '--data-dir', join(directory, 'evidence'), 'call', name, '--input', JSON.stringify(input)], { timeout: 10000 });
  processes++; assert.equal(stderr, ''); const result = JSON.parse(stdout); assert.equal(result.ok, true); return result.data;
};
const host = new Runtime('authority-sdk-smoke', [sdkPlugin({ url: values.url }), authorityPlugin({ directory })]);
try {
  await host.start(); const sdk = host.service(sdkConnection); const control = host.service(authority);
  const identity = sdk.describe().identity; assert.equal(identity.appBundleId, values.app); const target = authorityTarget(identity);
  const a = await cli('facet_task_create', { label: 'smoke-A' }); const b = await cli('facet_task_create', { label: 'smoke-B' });
  const first = await cli('facet_claim', { task: a.proof, targets: [target] }); assert.equal(first.status, 'granted');
  const waiting = await cli('facet_claim', { task: b.proof, targets: [target] }); assert.equal(waiting.status, 'queued');
  await cli('facet_lease_renew', { task: a.proof, lease: first.lease });
  await cli('facet_view', { task: b.proof, target });
  const status = await cli('facet_authority_status', { target }); assert.equal(status.holder.id, a.id); assert.equal(status.viewers.length, 1);
  assert.equal((await control.guard(a.proof, first.lease, () => sdk.read('getDeviceInfo'))).appBundleId, values.app);
  await cli('facet_release', { task: a.proof, lease: first.lease });
  const second = await cli('facet_claim_ticket', { task: b.proof, ticketId: waiting.ticketId }); assert.equal(second.status, 'granted');
  assert.ok(second.lease.fenceEpoch > first.lease.fenceEpoch);
  let staleSent = false;
  await assert.rejects(control.guard(a.proof, first.lease, async () => { staleSent = true; return sdk.read('getDeviceInfo'); }), error => error.code === 'E_FENCE_STALE');
  assert.equal(staleSent, false);
  await control.guard(b.proof, second.lease, () => sdk.read('getDeviceInfo'));
  await cli('facet_task_close', { task: b.proof });
  assert.deepEqual((await control.status(target)).viewers, []);
  const expiring = await cli('facet_claim', { task: a.proof, targets: [target], ttlSeconds: 1 });
  await delay(Math.max(0, expiring.lease.expiresAt - Date.now()) + 30);
  await assert.rejects(control.guard(a.proof, expiring.lease, () => sdk.read('getDeviceInfo')), error => error.code === 'E_FENCE_STALE');
  await cli('facet_task_close', { task: a.proof });
  assert.equal((await control.status(target)).holder, null);
  console.log(JSON.stringify({ result: 'PASS', platform: identity.deviceType, cliProcesses: processes, scope: 'shared-host-directory', checks: ['task-token', 'cross-process-claim', 'renew', 'FIFO-promotion', 'viewer', 'stale-fence-before-real-SDK-dispatch', 'TTL', 'task-close-cleanup'] }));
} finally { await host.stop(); await rm(directory, { recursive: true, force: true }); }
