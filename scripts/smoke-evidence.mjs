import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { Runtime } from '../dist/runtime/host.js';
import { sdkPlugin } from '../dist/plugins/sdk-ws/index.js';
import { observeSdkPlugin } from '../dist/plugins/observe-sdk/index.js';
import { queryPlugin } from '../dist/plugins/query/index.js';
import { evidencePlugin } from '../dist/plugins/evidence/index.js';
import { observations } from '../dist/contracts/observation.js';
import { sdkConnection } from '../dist/contracts/sdk.js';
import { evidence } from '../dist/contracts/evidence.js';
import { query } from '../dist/contracts/query.js';
import { digest } from '../dist/plugins/evidence/package.js';

const { values } = parseArgs({ options: { url: { type: 'string' }, app: { type: 'string' } } });
if (!values.url || !values.app) throw new Error('Pass --url SDK_URL --app EXPECTED_APP_ID');
await mkdir('.run', { recursive: true });
const directory = await mkdtemp(resolve('.run/evidence-smoke-'));
let host = new Runtime('evidence-live', [sdkPlugin({ url: values.url }), observeSdkPlugin(), evidencePlugin({ directory: join(directory, 'store') })]);
try {
  await host.start();
  const snapshot = await host.service(observations).capture();
  assert.equal(snapshot.target.appId, values.app);
  const shot = await host.service(sdkConnection).read('getScreenshot');
  assert.ok(shot.base64, `Screenshot data missing: ${Object.keys(shot)}`);
  const asset = { name: 'screenshot.png', mimeType: 'image/png', bytes: Buffer.from(shot.base64, 'base64'), capturedAt: new Date().toISOString(), width: shot.width, height: shot.height };
  const saved = await host.service(evidence).save(snapshot, [asset], { title: 'Facet iOS smoke' });
  await host.stop();
  host = new Runtime('evidence-offline', [evidencePlugin({ directory: join(directory, 'store') }), queryPlugin()]);
  await host.start();
  const service = host.service(evidence);
  const loaded = await service.load(saved.id);
  assert.deepEqual(loaded.snapshot, snapshot);
  assert.equal(digest(loaded.assets[0].bytes), digest(asset.bytes));
  assert.equal(host.service(query).find(loaded.snapshot, { op: 'all' }).total, snapshot.nodes.length);
  const archive = await service.export(saved.id);
  await service.save(snapshot); // removable, unnamed evidence
  const imported = await service.import(archive);
  assert.notEqual(imported.id, saved.id);
  assert.equal(imported.snapshotId, snapshot.id);
  assert.equal(digest((await service.load(imported.id)).assets[0].bytes), digest(asset.bytes));
  const result = await service.prune({ maxCount: 1 });
  assert.equal(result.removed.length, 1);
  assert.equal(result.count, 2);
  assert.equal(result.overLimit, true); // pins survive even when over quota
  await service.pin(saved.id, false);
  assert.equal((await service.prune({ maxCount: 1 })).count, 1);
  console.log(JSON.stringify({ result: 'PASS', nodes: snapshot.nodes.length, screenshotBytes: asset.bytes.length, zipBytes: archive.length, checks: ['real-sdk', 'disk-restart', 'offline-query', 'zip-roundtrip', 'checksum', 'pin-retention'] }));
} finally { await host.stop(); await rm(directory, { recursive: true, force: true }); }
