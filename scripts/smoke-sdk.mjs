import assert from 'node:assert/strict';
import { parseArgs } from 'node:util';
import { Runtime } from '../dist/runtime/host.js';
import { sdkPlugin } from '../dist/plugins/sdk-ws/index.js';
import { sdkConnection } from '../dist/contracts/sdk.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Usage: node scripts/smoke-sdk.mjs --url ws://127.0.0.1:PORT --app EXPECTED_APP_ID');
const runtime = new Runtime('sdk-smoke', [sdkPlugin({ url: values.url })]);
try {
  await runtime.start();
  const sdk = runtime.service(sdkConnection);
  const first = sdk.describe();
  assert.equal(first.identity.appBundleId, values.app);
  const fresh = await sdk.read('getDeviceInfo');
  assert.equal(fresh.stableDeviceId, first.identity.stableDeviceId);
  assert.equal(sdk.describe().pending, 0);
  await runtime.setEnabled('builtin.sdk-ws', false);
  assert.deepEqual(runtime.snapshot().plugins[0].resources, []);
  assert.throws(() => sdk.describe(), /Stale service/);
  await runtime.setEnabled('builtin.sdk-ws', true);
  const resumed = runtime.service(sdkConnection).describe();
  assert.equal(resumed.identity.appBundleId, values.app);
  assert.notEqual(resumed.sessionId, first.sessionId);
  console.log(JSON.stringify({ result: 'PASS', checks: ['identity', 'read', 'cleanup', 'stale-reference', 'new-session'], platform: fresh.deviceType, app: values.app, screen: [fresh.screenWidth, fresh.screenHeight], sdk: fresh.sdkPackageVersion ?? null }));
} finally { await runtime.stop(); }
