import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence, type EvidenceAsset } from '../src/contracts/evidence.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

function snapshot(id: string, width: number, height: number) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width, height }, subitems: [] }] },
    { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: width, screenHeight: height, screenScale: 1 } });
}

async function solidPng(width: number, height: number, rgb: [number, number, number]): Promise<Uint8Array> {
  const { default: sharp } = await import('sharp');
  return new Uint8Array(await sharp({ create: { width, height, channels: 3, background: { r: rgb[0], g: rgb[1], b: rgb[2] } } }).png().toBuffer());
}

async function halfSplitPng(width: number, height: number, left: [number, number, number], right: [number, number, number]): Promise<Uint8Array> {
  const { default: sharp } = await import('sharp');
  const leftHalf = await sharp({ create: { width: width / 2, height, channels: 3, background: { r: left[0], g: left[1], b: left[2] } } }).png().toBuffer();
  return new Uint8Array(await sharp({ create: { width, height, channels: 3, background: { r: right[0], g: right[1], b: right[2] } } }).composite([{ input: leftHalf, top: 0, left: 0 }]).png().toBuffer());
}

it('samples the actual screenshot pixel at a logical coordinate', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-pixel-')); roots.push(directory);
  const runtime = new Runtime('pixel-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!; const tools = runtime.service(toolCatalog)!;
  // scale=1：纯绿截图。
  const plain = await store.save(snapshot('plain', 100, 100), [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(100, 100, [0, 180, 60]), width: 100, height: 100 }], { title: '纯色' });
  const sample = await tools.invoke('facet_pixel_color', { id: plain.id, x: 10, y: 20 });
  expect(sample.ok).toBe(true); if (!sample.ok) throw new Error(sample.error.message);
  expect(sample.data).toMatchObject({ coordinateSpace: 'screen-logical', screenshotAsset: 'screen.png', scale: 1, pixelX: 10, pixelY: 20, rgb: [0, 180, 60], hex: '#00b43c' });
  // radius 平均在纯色上不变（(2r-1)² 采样，radius 3 → 25）。
  const averaged = await tools.invoke('facet_pixel_color', { id: plain.id, x: 50, y: 50, radius: 3 });
  expect(averaged.data).toMatchObject({ rgb: [0, 180, 60], radius: 3, averaged: 25 });

  // scale=2（retina）：物理像素对齐。
  const retina = await store.save(snapshot('retina', 100, 100), [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(200, 200, [20, 40, 200]), width: 200, height: 200 }], { title: '2x' });
  const scaled = await tools.invoke('facet_pixel_color', { id: retina.id, x: 25, y: 40 });
  expect(scaled.data).toMatchObject({ scale: 2, pixelX: 50, pixelY: 80, rgb: [20, 40, 200], hex: '#1428c8' });

  // radius 平均跨界混合（50,50 半分图：box 覆盖左红右蓝 → R 与 B 均非零；G 恒为 0）。
  const split = await store.save(snapshot('split', 100, 100), [{ name: 'screen.png' as string, mimeType: 'image/png', bytes: await halfSplitPng(100, 100, [220, 0, 0], [0, 0, 220]), width: 100, height: 100 } as EvidenceAsset], { title: '半分' });
  const mixed = await tools.invoke('facet_pixel_color', { id: split.id, x: 50, y: 50, radius: 2 });
  const mixedRgb = (mixed.data as { rgb: number[] }).rgb;
  expect(mixedRgb[0]).toBeGreaterThan(0);
  expect(mixedRgb[2]).toBeGreaterThan(0);
  expect(mixedRgb[1]).toBe(0);

  // 拒绝路径：越界、无截图、比例不一致。
  await expect(tools.invoke('facet_pixel_color', { id: plain.id, x: 150, y: 20 })).resolves.toMatchObject({ ok: false, error: { code: 'E_PIXEL_BOUNDS' } });
  const noShot = await store.save(snapshot('noshot', 100, 100), [], { title: '无截图' });
  await expect(tools.invoke('facet_pixel_color', { id: noShot.id, x: 10, y: 10 })).resolves.toMatchObject({ ok: false, error: { code: 'E_PIXEL_SCREENSHOT' } });
  const odd = await store.save(snapshot('odd', 100, 100), [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(100, 50, [0, 0, 0]), width: 100, height: 50 }], { title: '比例不符' });
  await expect(tools.invoke('facet_pixel_color', { id: odd.id, x: 10, y: 10 })).resolves.toMatchObject({ ok: false, error: { code: 'E_PIXEL_RATIO' } });
}, 20000);
