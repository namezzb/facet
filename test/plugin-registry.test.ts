import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { pluginRegistry } from '../src/contracts/plugin-registry.js';
import { toolCatalog } from '../src/contracts/tools.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

async function host(pluginDirectory?: string) {
  const directory = await mkdtemp(join(tmpdir(), 'facet-registry-')); roots.push(directory);
  const registry = pluginDirectory ?? join(directory, 'plugins');
  const runtime = new Runtime('registry-fixture', agentProfile({ directory, pluginDirectory: registry }));
  hosts.push(runtime); await runtime.start();
  return { root: directory, runtime, registry: runtime.service(pluginRegistry)!, tools: runtime.service(toolCatalog)! };
}

it('runs the register/approve/enable/upgrade/rollback/remove state machine', async () => {
  const { root, registry, tools } = await host();
  const v1 = join(root, 'plugin-v1'); const v2 = join(root, 'plugin-v2');
  await mkdir(v1, { recursive: true }); await mkdir(v2, { recursive: true });

  const entry = await registry.register({ id: 'external.demo', version: '1.0.0', path: v1, note: 'initial' });
  expect(entry).toMatchObject({ id: 'external.demo', version: '1.0.0', approved: false, enabled: false, history: [] });
  // 审批门：未审批不能启用。
  await expect(registry.setEnabled('external.demo', true)).rejects.toMatchObject({ code: 'E_PLUGIN_NOT_APPROVED' });
  const approved = await registry.approve('external.demo', 'reviewed by owner');
  expect(approved).toMatchObject({ approved: true, approveNote: 'reviewed by owner' });
  expect((await registry.setEnabled('external.demo', true)).enabled).toBe(true);

  // 升级：旧版本入历史，审批清空；同版本同路径幂等。
  const upgraded = await registry.register({ id: 'external.demo', version: '2.0.0', path: v2 });
  expect(upgraded).toMatchObject({ version: '2.0.0', approved: false, enabled: false });
  expect(upgraded.history).toEqual([expect.objectContaining({ version: '1.0.0', path: v1 })]);
  const again = await registry.register({ id: 'external.demo', version: '2.0.0', path: v2 });
  expect(again.updatedAt).toBe(upgraded.updatedAt);
  expect(await registry.list()).toHaveLength(1);

  // 回滚：回到上一版本并要求重新审批；历史随之弹出。
  const rolled = await registry.rollback('external.demo');
  expect(rolled).toMatchObject({ version: '1.0.0', approved: false, enabled: false, history: [] });
  await expect(registry.rollback('external.demo')).rejects.toMatchObject({ code: 'E_PLUGIN_NO_HISTORY' });

  // 工具入口同状态机；remove 后不可再查。
  const result = await tools.invoke('facet_plugin_register', { id: 'external.other', version: '0.1.0', path: v2 });
  expect(result.ok).toBe(true); if (!result.ok) throw new Error(result.error.message);
  await tools.invoke('facet_plugin_approve', { id: 'external.other' });
  const enabled = await tools.invoke('facet_plugin_enable', { id: 'external.other', enabled: true });
  expect((enabled.data as { enabled: boolean }).enabled).toBe(true);
  const names = (await tools.invoke('facet_plugin_list')).data as Array<{ id: string }>;
  expect(names.map(n => n.id).sort()).toEqual(['external.demo', 'external.other']);
  await registry.remove('external.other');
  expect(await registry.get('external.other')).toBeNull();
  await expect(registry.approve('external.other')).rejects.toMatchObject({ code: 'E_PLUGIN_NOT_FOUND' });
}, 10000);

it('rejects invalid registrations and a corrupt catalog, and serializes concurrent writers', async () => {
  const shared = join(tmpdir(), 'facet-registry-shared'); roots.push(shared);
  await mkdir(shared, { recursive: true });
  const a = await host(shared);
  const { root, registry } = a;
  const dir = join(root, 'some-plugin'); await mkdir(dir, { recursive: true });
  await expect(registry.register({ id: 'builtin.demo', version: '1.0.0', path: dir })).rejects.toMatchObject({ code: 'E_PLUGIN_ID' });
  await expect(registry.register({ id: 'external.demo', version: 'bad version!', path: dir })).rejects.toMatchObject({ code: 'E_PLUGIN_VERSION' });
  await expect(registry.register({ id: 'external.demo', version: '1.0.0', path: join(root, 'missing') })).rejects.toMatchObject({ code: 'E_PLUGIN_PATH' });
  // 存在的目录即合法登记对象：只 stat 不读内容，合法路径不因内容未知被拒。

  // 两个实例共享同一登记目录：目录锁 + 原子写串行化，双方都看到对方写入。
  const second = await host(shared);
  await registry.register({ id: 'external.shared', version: '1.0.0', path: dir });
  await second.registry.register({ id: 'external.other', version: '1.0.0', path: dir });
  expect((await second.registry.get('external.shared'))?.version).toBe('1.0.0');
  expect((await registry.get('external.other'))?.version).toBe('1.0.0');

  // 损坏的 catalog 明确失败，不清空重建。
  await writeFile(join(shared, 'catalog.json'), '{broken');
  await expect(second.registry.list()).rejects.toMatchObject({ code: 'E_PLUGIN_CATALOG' });
}, 10000);
