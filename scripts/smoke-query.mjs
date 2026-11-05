import assert from 'node:assert/strict';
import { parseArgs } from 'node:util';
import { Runtime } from '../dist/runtime/host.js';
import { sdkPlugin } from '../dist/plugins/sdk-ws/index.js';
import { observeIosPlugin } from '../dist/plugins/observe-ios/index.js';
import { queryPlugin } from '../dist/plugins/query/index.js';
import { observations } from '../dist/contracts/observation.js';
import { query } from '../dist/contracts/query.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Pass --url SDK_URL --app EXPECTED_APP_ID');
const host = new Runtime('query-smoke', [sdkPlugin({ url: values.url }), observeIosPlugin(), queryPlugin()]);
try {
  await host.start();
  const snapshot = await host.service(observations).capture();
  assert.equal(snapshot.target.appId, values.app);
  // Query's only input is data: it remains usable after all device plugins stop.
  await host.setEnabled('builtin.sdk-ws', false);
  const service = host.service(query);
  const all = service.find(snapshot, { op: 'all' }, { limit: 50000 });
  assert.equal(all.total, snapshot.nodes.length);
  const textNode = all.nodes.find(n => n.text);
  assert.ok(textNode);
  const matches = service.find(snapshot, { op: 'match', by: 'text', value: textNode.text });
  assert.ok(matches.nodes.some(n => n.ref === textNode.ref));
  const exact = service.find(snapshot, { op: 'match', by: 'ref', value: textNode.ref }, { strict: true }).nodes[0];
  assert.deepEqual(service.detail(snapshot, exact.ref), exact);
  const frame = exact.frame;
  if (frame?.width > 0 && frame.height > 0) assert.ok(service.atPoint(snapshot, frame.x + frame.width / 2, frame.y + frame.height / 2).candidates.some(n => n.ref === exact.ref));
  assert.throws(() => service.find(snapshot, { op: 'all' }, { strict: true, limit: 1 }), /exactly one/);
  console.log(JSON.stringify({ result: 'PASS', nodes: all.total, textMatches: matches.total, deviceDisconnected: true, checks: ['offline-query', 'text', 'strict', 'detail', 'geometry-candidates'] }));
} finally { await host.stop(); }
