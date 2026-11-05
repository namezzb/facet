import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { profile } from '../src/profiles.js';
import { remoteClientPlugin } from '../src/plugins/remote-client/index.js';
import { commandLine } from '../src/plugins/cli/index.js';
import { evidence } from '../src/contracts/evidence.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', frame: { x: 10, y: 20, width: 80, height: 30 }, subitems: [] },
  ] }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}

it('forwards the remote device-host tool surface over loopback HTTP', async () => {
  // 远端 device-host：真实 Inspector HTTP 面 + 本地插件。
  const directory = await mkdtemp(join(tmpdir(), 'facet-remote-host-')); roots.push(directory);
  let hostUrl = '';
  const host = new Runtime('device-inspector', profile('device-inspector', {
    port: 0, instanceId: 'remote-host', shutdownToken: 'secret', directory,
    onReady(value) { hostUrl = value; }, onStop() {}, readExample() { return null; },
  }));
  hosts.push(host); await host.start();
  const saved = await host.service(evidence)!.save(snapshot('remote'));

  // 客户端：无本地插件，commandLine 完全转发远端 /api/tools。
  const client = new Runtime('remote-client', [remoteClientPlugin(hostUrl)]);
  hosts.push(client); await client.start();
  const cli = client.service(commandLine)!;
  const tools = await cli.tools();
  const names = (tools as Array<{ name: string }>).map(tool => tool.name);
  expect(names).toContain('facet_evidence_list');
  expect(names).toContain('facet_review_list');
  const list = await cli.call('facet_evidence_list', {});
  expect(list.ok).toBe(true); if (!list.ok) throw new Error(list.error.message);
  expect((list.data as Array<{ id: string }>)).toEqual([expect.objectContaining({ id: saved.id })]);
  const load = await cli.call('facet_evidence_load', { id: saved.id });
  expect((load.data as { snapshot: { id: string } }).snapshot.id).toBe('remote');
  // 远端错误语义原样转发（未知工具/坏参数）。
  const missing = await cli.call('facet_nope', {});
  expect(missing).toMatchObject({ ok: false, error: { code: 'E_TOOL_UNAVAILABLE' } });
  const badArgs = await cli.call('facet_evidence_load', { id: 'not-a-uuid' });
  expect(badArgs).toMatchObject({ ok: false, error: { code: 'E_EVIDENCE_ID' } });
  // 坏 timeout 同步拒绝；带凭据/非 http(s) URL 拒绝。
  await expect(async () => cli.call('facet_evidence_list', {}, { timeoutMs: 0 })).rejects.toMatchObject({ code: 'E_REMOTE_TIMEOUT' });
  expect(() => remoteClientPlugin('http://user:pw@127.0.0.1:1/')).toThrow('credential-free');
  expect(() => remoteClientPlugin('ftp://127.0.0.1/')).toThrow('credential-free');
  // 主机关闭后客户端调用明确报错（传输失败直接抛出，不静默也不冒充工具结果）。
  await host.stop();
  await expect(cli.call('facet_evidence_list', {}, { timeoutMs: 2000 })).rejects.toThrow();
}, 20000);
