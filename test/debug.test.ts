import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { WebSocketServer } from 'ws';
import { Runtime } from '../src/runtime/host.js';
import { sdkPlugin } from '../src/plugins/sdk-ws/index.js';
import { authorityPlugin } from '../src/plugins/authority/index.js';
import { authority, authorityTarget } from '../src/contracts/authority.js';
import { sdkConnection } from '../src/contracts/sdk.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { toolCatalogPlugin } from '../src/plugins/tools/catalog.js';
import { debugToolsPlugin } from '../src/plugins/tools/debug.js';
import { debugControl } from '../src/contracts/debug.js';

it('guards native debug calls, checks platform features and preserves unknown without retry', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-debug-'));
  const server = new WebSocketServer({ host: '127.0.0.1', port: 0 });
  await once(server, 'listening');
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('Missing fixture address');
  const info = { deviceType: 'android', appBundleId: 'fixture', stableDeviceId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 2 };
  const writes: Record<string, unknown>[] = []; let disconnect = false;
  const status = { schema: 'facet.debug-leases.v1', leases: [{ feature: 'watcher', active: false }] };
  server.on('connection', ws => ws.on('message', data => {
    const req = JSON.parse(data.toString());
    let result: unknown;
    if (req.method === 'getDeviceInfo') result = info;
    else if (req.method === 'getBuiltinPlugins') result = { plugins: [{ id: 'debug', enabled: true, methods: ['getDebugLeases', 'setDebugLease', 'releaseDebugLease', 'handleDebugWatcher', 'setDesignMode'] }] };
    else if (req.method === 'getDebugLeases') result = status;
    else { writes.push(req.params); if (disconnect) { ws.close(); return; } result = status; }
    ws.send(JSON.stringify({ type: 'response', tag: req.tag, result }));
  }));
  const runtime = new Runtime('debug-fixture', [toolCatalogPlugin(), debugToolsPlugin(), authorityPlugin({ directory }), sdkPlugin({ url: `ws://127.0.0.1:${address.port}`, enableDebug: true })]);
  try {
    await runtime.start();
    const permissions = runtime.service(authority)!;
    const task = await permissions.createTask('debug-fixture', 120);
    const granted = await permissions.claim(task.proof, [authorityTarget(info)], { ttlSeconds: 60 });
    if (granted.status !== 'granted') throw new Error('Missing fixture lease');
    const base = { task: task.proof, lease: granted.lease, sessionId: runtime.service(sdkConnection)!.describe().sessionId };
    const debug = runtime.service(debugControl)!;
    const catalog = runtime.service(toolCatalog)!;
    expect(catalog.list().map(tool => tool.name)).toEqual(['facet_debug_status', 'facet_debug_control']);
    expect(await catalog.invoke('facet_debug_status')).toMatchObject({ ok: true, data: { leases: status } });
    expect(await catalog.invoke('facet_debug_control', { ...base, operation: { kind: 'rawCommand' } })).toMatchObject({ ok: false, error: { code: 'E_TOOL_ARGS' } });
    const configure = { kind: 'configure' as const, feature: 'watcher' as const, config: { enabled: true, rules: [] }, ttlMs: 1000 };
    expect((await debug.control({ ...base, sessionId: 'stale', operation: configure })).state).toBe('not-dispatched');
    expect(writes).toHaveLength(0);
    expect((await debug.control({ ...base, operation: { ...configure, feature: 'popupShield', config: { enabled: true } } })).error?.code).toBe('E_DEBUG_UNAVAILABLE');
    expect(writes).toHaveLength(0);
    expect((await debug.control({ ...base, operation: configure })).state).toBe('acknowledged');
    expect(writes[0]).toMatchObject({ ttlMs: 1000, feature: 'watcher', holder: expect.stringMatching(/^[a-f0-9]{64}$/) });
    expect(JSON.stringify(writes)).not.toContain(task.proof.token);
    expect((await debug.control({ ...base, operation: { kind: 'release', feature: 'watcher' } })).state).toBe('acknowledged');
    expect(writes[1]?.holder).toBe(writes[0]?.holder);
    disconnect = true;
    expect((await debug.control({ ...base, operation: { kind: 'handleWatcher' } })).state).toBe('unknown');
    expect(writes).toHaveLength(3);
  } finally {
    await runtime.stop();
    for (const ws of server.clients) ws.terminate();
    await new Promise<void>(resolve => server.close(() => resolve()));
    await rm(directory, { recursive: true, force: true });
  }
});
