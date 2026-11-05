import { mkdtemp, rm, utimes, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence } from '../src/contracts/evidence.js';
import { toolCatalog, type ToolSpec } from '../src/contracts/tools.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

async function host(designCatalog?: string) {
  const root = await mkdtemp(join(tmpdir(), 'facet-token-catalog-')); roots.push(root);
  const runtime = new Runtime('token-catalog-fixture', agentProfile({ directory: root, ...(designCatalog ? { designCatalog } : {}) }));
  hosts.push(runtime); await runtime.start();
  return { root, runtime, store: runtime.service(evidence)!, tools: runtime.service(toolCatalog)! };
}

function snapshot(id: string, extraButton = true) {
  const subitems: unknown[] = [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', frame: { x: 10, y: 20, width: 80, height: 30 }, backgroundColor: '#FF3B82F6', textColor: '#FFFFFFFF', textSize: 17, subitems: [] },
    { cls: 'Label', oid: 3, text: 'Plain', frame: { x: 10, y: 60, width: 80, height: 20 }, textColor: '#FF663366', textSize: 13, subitems: [] },
  ];
  if (!extraButton) subitems.splice(0, 1);
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}

const catalog = (version: string, platform: string, brand: string, modes: Record<string, string[]>) => ({
  id: 'fixture-tokens', version, platform, modes,
  tokens: [
    { name: 'color.brand', type: 'color', values: [{ when: { theme: modes['theme']?.[0] ?? 'light' }, value: brand }] },
    { name: 'color.text.primary', type: 'color', values: [{ when: {}, value: '#FFFFFF' }] },
    { name: 'font.body', type: 'fontSize', values: [{ when: {}, value: 17 }] },
  ],
});

async function catalogDir(files: Record<string, unknown>) {
  const dir = await mkdtemp(join(tmpdir(), 'facet-catalog-')); roots.push(dir);
  for (const [name, value] of Object.entries(files)) await writeFile(join(dir, name), typeof value === 'string' ? value : JSON.stringify(value));
  return dir;
}

const names = (tools: ToolSpec[]) => tools.map(t => t.name);

it('resolves the assembled file catalog: default/version/label selection, platform scoping and statuses', async () => {
  const dir = await catalogDir({
    'catalog.json': catalog('2026-11-01', 'ios', '#3B82F6', { theme: ['light', 'dark'] }),
    'dark.catalog.json': catalog('2026-11-05', 'ios', '#0A2540', { theme: ['dark'] }),
    'android-legacy.catalog.json': catalog('2025-01-01', 'android', '#3B82F6', { theme: ['light'] }),
  });
  const h = await host(dir);
  const saved = await h.store.save(snapshot('a'));
  const base = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id });
  expect(base.ok).toBe(true); if (!base.ok) throw new Error(base.error.message);
  expect(base.data).toMatchObject({
    status: 'ok', platform: 'ios', modeSource: 'none',
    catalog: { id: 'fixture-tokens', version: '2026-11-01', platform: 'ios' },
    catalogVersions: [
      { version: '2026-11-01', label: 'catalog', default: true },
      { version: '2026-11-05', label: 'dark' },
    ],
  });
  const data = base.data as { coverage: { rows: number; tagged: number }; results: Array<{ nodes: Array<{ findings: Array<{ field: string; status: string; token?: string; provenance: string }> }> }> };
  expect(data.coverage.rows).toBeGreaterThanOrEqual(4);
  const findings = data.results.flatMap(r => r.nodes.flatMap(n => n.findings));
  expect(findings).toContainEqual(expect.objectContaining({ field: 'style.backgroundColor', status: 'match', token: 'color.brand', provenance: 'value' }));
  expect(findings).toContainEqual(expect.objectContaining({ field: 'textStyle.textColor', status: 'offPalette' }));
  expect(findings.find(f => f.field === 'textStyle.fontSize' && f.token === 'font.body')).toMatchObject({ status: 'match' });

  const labelPick = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, catalogVersion: 'dark' });
  expect(labelPick.ok).toBe(true); if (!labelPick.ok) throw new Error(labelPick.error.message);
  expect(labelPick.data).toMatchObject({ status: 'ok', catalog: { version: '2026-11-05' }, modeSource: 'none' });

  const platformScope = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, catalogVersion: 'android-legacy' });
  expect(platformScope.data).toMatchObject({ status: 'unknownVersion', available: ['catalog', 'dark'] });

  const axes = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, axes: { theme: 'dark' } });
  expect(axes.data).toMatchObject({ status: 'ok', modeSource: 'request', axes: { theme: 'dark' } });

  const filtered = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, status: ['match'] });
  const kept = (filtered.data as typeof data).results.flatMap(r => r.nodes.flatMap(n => n.findings));
  expect(kept.length).toBeGreaterThan(0);
  expect(kept.every(f => f.status === 'match')).toBe(true);

  const summary = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, summary: true });
  expect(summary.data).toHaveProperty('coverage');
  expect(summary.data).not.toHaveProperty('results');

  // 换掉默认 catalog 内容并推进 mtime：provider 必须重读文件而不是吃旧缓存。
  const path = join(dir, 'catalog.json');
  await writeFile(path, JSON.stringify(catalog('2026-11-01', 'ios', '#112233', { theme: ['light', 'dark'] })));
  await utimes(path, new Date(), new Date(Date.now() + 5000));
  const changed = await h.tools.invoke('facet_design_tokens_catalog', { id: saved.id, status: ['match'] });
  const changedFindings = (changed.data as typeof data).results.flatMap(r => r.nodes.flatMap(n => n.findings));
  expect(changedFindings.find(f => f.field === 'style.backgroundColor' && f.status === 'match')).toBeUndefined();
}, 10000);

it('reports honest catalog states: unknown version, invalid default and no default file', async () => {
  const empty = await catalogDir({});
  const a = await host(empty);
  const saved = await a.store.save(snapshot('a'));
  const none = await a.tools.invoke('facet_design_tokens_catalog', { id: saved.id });
  expect(none.data).toMatchObject({ status: 'noCatalog', catalogVersions: [] });

  const onlyExtra = await catalogDir({ 'extra.catalog.json': catalog('x1', 'ios', '#3B82F6', { theme: ['light'] }) });
  const b = await host(onlyExtra);
  const noDefault = await b.tools.invoke('facet_design_tokens_catalog', { id: (await b.store.save(snapshot('b'))).id });
  expect(noDefault.data).toMatchObject({ status: 'noCatalog', catalogVersions: [{ version: 'x1', label: 'extra' }] });

  const broken = await catalogDir({ 'catalog.json': '{invalid json' });
  const c = await host(broken);
  const invalid = await c.tools.invoke('facet_design_tokens_catalog', { id: (await c.store.save(snapshot('c'))).id });
  expect(invalid.data).toMatchObject({ status: 'invalidCatalog', problems: [expect.stringContaining('catalog.json')] });
}, 10000);

it('pairs across modes and rejects root-count mismatch; the tool stays absent without catalog assembly', async () => {
  const dir = await catalogDir({ 'catalog.json': catalog('2026-11-01', 'ios', '#3B82F6', { theme: ['light', 'dark'] }) });
  const h = await host(dir);
  const single = await h.store.save(snapshot('a'));
  const other = await h.store.save(snapshot('b'));
  const paired = await h.tools.invoke('facet_design_tokens_catalog', { id: single.id, pairWith: other.id });
  expect(paired.ok).toBe(true); if (!paired.ok) throw new Error(paired.error.message);
  expect(paired.data).toMatchObject({ status: 'ok', pairedWith: other.id });

  // 用两个真实根的快照验证根数不匹配的显式拒绝
  const two = normalizeSdk({ displayItems: [
    { cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [] },
    { cls: 'Window', oid: 2, frame: { x: 400, y: 0, width: 400, height: 800 }, subitems: [] },
  ] }, { id: 'two', sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 800, screenHeight: 800, screenScale: 1 } });
  const twoRoots = await h.store.save(two);
  const rejected = await h.tools.invoke('facet_design_tokens_catalog', { id: twoRoots.id, pairWith: single.id });
  expect(rejected).toMatchObject({ ok: false, error: { code: 'E_TOOL_ARGS', message: expect.stringContaining('root count') } });

  const plain = await host();
  const offline = plain.tools.list();
  expect(names(offline)).toContain('facet_design_tokens');
  expect(names(offline)).not.toContain('facet_design_tokens_catalog');
}, 10000);
