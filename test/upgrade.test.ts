import { createServer, type Server } from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { compareReleaseVersions, isComparableReleaseVersion, parseReleaseCatalog, selectReleaseUpdates } from '../src/adapters/release-catalog.js';

const roots: string[] = []; const hosts: Runtime[] = []; const servers: Server[] = [];
afterEach(async () => {
  for (const host of hosts.splice(0).reverse()) await host.stop();
  for (const server of servers.splice(0)) await new Promise<void>(resolve => server.close(() => resolve()));
  for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true });
});

function record(overrides: Record<string, unknown>): Record<string, unknown> {
  return { version: '1.0.0', channel: 'stable', status: 'ready', notifyEnabled: true, publishedAt: null, revision: 1, updatedAt: '2026-11-05T00:00:00Z',
    notes: { summary: 's', changes: [], breakingChanges: [], upgradeNotes: [] }, components: [], requirements: {}, ...overrides };
}
const catalog = (releases: Record<string, unknown>[]) => ({ schemaVersion: 1, catalogRevision: 7, updatedAt: '2026-11-05T00:00:00Z', releases });

it('compares release versions and selects eligible updates', () => {
  expect(isComparableReleaseVersion('0.9.2-c517fc51a')).toBe(false);
  expect(isComparableReleaseVersion('1.2.3')).toBe(true);
  expect(isComparableReleaseVersion('1.2.3-beta.4')).toBe(true);
  expect(compareReleaseVersions('1.2.3', '1.2.3')).toBe(0);
  expect(compareReleaseVersions('1.10.0', '1.9.0')).toBe(1);
  expect(compareReleaseVersions('1.2.3-beta.4', '1.2.3-beta.10')).toBe(-1);
  expect(compareReleaseVersions('1.2.3', '1.2.3-beta.4')).toBe(1);
  expect(compareReleaseVersions('1.2.3', '0.9.2-c517fc51a')).toBeNull();

  const parsed = parseReleaseCatalog(catalog([
    record({ version: '1.1.0', notes: { summary: '新增', changes: ['a'], breakingChanges: ['b'], upgradeNotes: ['c'] } }),
    record({ version: '1.0.5', notifyEnabled: false }),
    record({ version: '1.0.0', status: 'withdrawn', withdrawal: 'x' }),
    record({ version: '0.9.0', channel: 'beta' }),
  ]));
  const stable = selectReleaseUpdates(parsed.releases, '1.0.0', 'stable');
  expect(stable.available?.version).toBe('1.1.0');
  expect(stable.recommended?.version).toBe('1.1.0');
  // 渠道：stable 看不到 beta 版本；beta 渠道能看 stable。
  expect(selectReleaseUpdates(parsed.releases, '1.0.4', 'stable').available?.version).toBe('1.1.0');
  expect(selectReleaseUpdates(parsed.releases, '1.1.0', 'stable').available).toBeNull();
  // requirements：平台不匹配/Node 过低不推荐，但 available 照实报（旧语义）。
  const restricted = parseReleaseCatalog(catalog([
    record({ version: '1.2.0', requirements: { platforms: ['darwin'] } }),
    record({ version: '1.3.0', requirements: { nodeMinVersion: '99.0.0' } }),
  ]));
  const onLinux = selectReleaseUpdates(restricted.releases, '1.0.0', 'stable', { platform: 'linux' });
  expect(onLinux.available?.version).toBe('1.3.0');
  expect(onLinux.recommended?.version).toBe('1.3.0');
  const oldNode = selectReleaseUpdates(restricted.releases, '1.0.0', 'stable', { nodeVersion: '20.0.0' });
  expect(oldNode.available?.version).toBe('1.2.0');

  // 解析校验：draft 不得发布、版本重复、坏结构拒绝。
  expect(() => parseReleaseCatalog(catalog([record({ status: 'draft' })]))).toThrow('draft');
  expect(() => parseReleaseCatalog(catalog([record({ version: '1.0.0' }), record({ version: '1.0.0', revision: 2 })]))).toThrow('duplicate');
  expect(() => parseReleaseCatalog({ schemaVersion: 2, releases: [] })).toThrow('schema');
  expect(() => parseReleaseCatalog(catalog([record({ updatedAt: 'yesterday' })]))).toThrow('timestamp');
});

it('checks updates against a loopback catalog with TTL caching and honest failures', async () => {
  let hits = 0;
  const server = createServer((req, res) => {
    hits++;
    if (req.url === '/bad') { res.writeHead(500); res.end('nope'); return; }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(catalog([record({ version: '0.2.0', notes: { summary: '修复', changes: ['x'], breakingChanges: [], upgradeNotes: [] } })])));
  });
  servers.push(server);
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as { port: number }).port;

  const directory = await mkdtemp(join(tmpdir(), 'facet-upgrade-')); roots.push(directory);
  const runtime = new Runtime('upgrade-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const tools = runtime.service(toolCatalog)!;

  // 未提供 URL 明确报错；非 loopback HTTP 拒绝。
  await expect(tools.invoke('facet_upgrade_check', {})).resolves.toMatchObject({ ok: false, error: { code: 'E_CATALOG_URL' } });
  await expect(tools.invoke('facet_upgrade_check', { url: 'http://example.com/catalog.json' })).resolves.toMatchObject({ ok: false, error: { code: 'E_CATALOG_URL' } });
  // 带凭据的 URL 拒绝。
  await expect(tools.invoke('facet_upgrade_check', { url: `http://user:pw@127.0.0.1:${port}/catalog.json` })).resolves.toMatchObject({ ok: false, error: { code: 'E_CATALOG_URL' } });

  const check = await tools.invoke('facet_upgrade_check', { url: `http://127.0.0.1:${port}/catalog.json`, currentVersion: '0.1.0' });
  expect(check.ok).toBe(true); if (!check.ok) throw new Error(check.error.message);
  expect(check.data).toMatchObject({ currentVersion: '0.1.0', currentVersionComparable: true, catalogRevision: 7, fresh: true, error: null, updateAvailable: true });
  expect((check.data as { available: { version: string } }).available.version).toBe('0.2.0');
  // TTL 内重复调用不再发请求。
  await tools.invoke('facet_upgrade_check', { url: `http://127.0.0.1:${port}/catalog.json`, currentVersion: '0.1.0' });
  expect(hits).toBe(1);
  // 不可比版本如实标注：available null 但 updateAvailable 不冒充。
  const incomparable = await tools.invoke('facet_upgrade_check', { url: `http://127.0.0.1:${port}/catalog.json`, currentVersion: '0.1.0-c517fc51a' });
  expect(incomparable.data).toMatchObject({ currentVersionComparable: false, available: null, recommended: null, updateAvailable: false, fresh: true });
}, 15000);

it('records catalog failures honestly and backs off within the retry window', async () => {
  let hits = 0;
  const server = createServer((req, res) => { hits++; res.writeHead(500); res.end('nope'); });
  servers.push(server);
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as { port: number }).port;
  const directory = await mkdtemp(join(tmpdir(), 'facet-upgrade-bad-')); roots.push(directory);
  const runtime = new Runtime('upgrade-bad', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const tools = runtime.service(toolCatalog)!;
  const failing = await tools.invoke('facet_upgrade_check', { url: `http://127.0.0.1:${port}/catalog.json`, currentVersion: '0.1.0' });
  expect(failing.ok).toBe(true);
  expect(failing.data).toMatchObject({ fresh: false, error: expect.stringContaining('500'), available: null, updateAvailable: false });
  // 失败后 30 秒退避：再次调用（含 force）也不发请求。
  await tools.invoke('facet_upgrade_check', { url: `http://127.0.0.1:${port}/catalog.json`, force: true });
  expect(hits).toBe(1);
}, 15000);
