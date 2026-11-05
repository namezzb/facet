import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { toolCatalog } from '../src/contracts/tools.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

it('reports per-tool readiness without letting one failure break the report', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-deps-')); roots.push(directory);
  const runtime = new Runtime('deps-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const result = await runtime.service(toolCatalog)!.invoke('facet_dependencies', {});
  expect(result.ok).toBe(true); if (!result.ok) throw new Error(result.error.message);
  const probes = result.data as Array<Record<string, unknown>>;
  expect(probes.map(probe => probe['capability'])).toEqual(['node', 'adb', 'hdc', 'simctl', 'go-ios', 'ffmpeg']);
  // 结构：每项有 requiredFor；available 与 error 互斥；可用项带回 executable/version（node 恒真）。
  for (const probe of probes) {
    expect(Array.isArray(probe['requiredFor'])).toBe(true);
    expect(typeof probe['available']).toBe('boolean');
    if (probe['available'] === true) {
      expect(probe['error']).toBeUndefined();
      expect(probe['executable']).toBeDefined();
    } else {
      expect(typeof probe['error']).toBe('string');
      expect(probe['executable']).toBeUndefined();
    }
  }
  const node = probes[0]!;
  expect(node).toMatchObject({ capability: 'node', available: true, version: process.versions.node, requiredFor: ['runtime'] });
  // 本机环境事实：ffmpeg 已在视频批次中实际使用，探针应报可用且带版本行。
  const ffmpeg = probes.at(-1)!;
  expect(ffmpeg['available']).toBe(true);
  expect(typeof ffmpeg['version']).toBe('string');
}, 20000);
