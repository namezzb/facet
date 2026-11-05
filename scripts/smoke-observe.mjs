import assert from 'node:assert/strict';
import { parseArgs } from 'node:util';
import { Runtime } from '../dist/runtime/host.js';
import { sdkPlugin } from '../dist/plugins/sdk-ws/index.js';
import { observeSdkPlugin } from '../dist/plugins/observe-sdk/index.js';
import { observations } from '../dist/contracts/observation.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Pass --url SDK_URL --app EXPECTED_APP_ID');
const runtime = new Runtime('observe-smoke', [sdkPlugin({ url: values.url }), observeSdkPlugin()]);
try {
  await runtime.start();
  const service = runtime.service(observations);
  const full = await service.capture();
  assert.equal(full.target.appId, values.app);
  assert.ok(full.nodes.length > 0);
  assert.ok(full.nodes.some(node => node.text || node.label));
  assert.equal(new Set(full.nodes.map(node => node.ref)).size, full.nodes.length);
  const minimal = await service.capture({ mode: 'minimal' });
  assert.notEqual(minimal.id, full.id);
  assert.equal(minimal.sessionId, full.sessionId);
  assert.ok(minimal.nodes.length > 0);
  const count = full.nodes.length;
  full.nodes.length = 0;
  assert.equal(service.get(full.id).nodes.length, count);
  await runtime.setEnabled('builtin.sdk-ws', false);
  assert.equal(runtime.snapshot().plugins.find(p => p.id === 'builtin.observe-sdk').state, 'blocked');
  await runtime.setEnabled('builtin.sdk-ws', true);
  const resumed = await runtime.service(observations).capture();
  assert.notEqual(resumed.sessionId, full.sessionId);
  console.log(JSON.stringify({ result: 'PASS', platform: 'ios', nodes: count, minimalNodes: minimal.nodes.length, checks: ['full', 'minimal', 'unique-refs', 'immutable-cache', 'dependency-recovery'] }));
} finally { await runtime.stop(); }
