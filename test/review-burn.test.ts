import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence, type EvidenceAsset } from '../src/contracts/evidence.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';
import { shapeBounds } from '../src/adapters/reviews/burn.js';

const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

function snapshot(id: string, width = 100, height = 100) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width, height }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', frame: { x: 20, y: 20, width: 40, height: 20 }, subitems: [] },
  ] }] }, { id, sessionId: 'fixture', mode: 'full', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: width, screenHeight: height, screenScale: 1 } });
}

async function solidPng(width: number, height: number, rgb: [number, number, number]): Promise<Uint8Array> {
  const { default: sharp } = await import('sharp');
  return new Uint8Array(await sharp({ create: { width, height, channels: 3, background: { r: rgb[0], g: rgb[1], b: rgb[2] } } }).png().toBuffer());
}

async function pixel(png: Uint8Array, x: number, y: number): Promise<[number, number, number]> {
  const { default: sharp } = await import('sharp');
  const { data, info } = await sharp(Buffer.from(png)).raw().toBuffer({ resolveWithObject: true });
  const i = (y * info.width + x) * info.channels;
  return [data[i]!, data[i + 1]!, data[i + 2]!];
}

it('burns the review overlay into the screenshot and crops around a review', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-burn-')); roots.push(directory);
  const runtime = new Runtime('burn-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!; const tools = runtime.service(toolCatalog)!;
  // 100x100 纯红截图（逻辑 100x100，scale=1）。
  const snap = snapshot('burn');
  const saved = await store.save(snap, [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(100, 100, [200, 0, 0]), width: 100, height: 100 }], { title: '烧录证据' });
  const created = await tools.invoke('facet_review_create', { requestId: 'burn-1', evidenceId: saved.id, text: '红底上的一块区域', shape: { kind: 'rect', rect: { x: 10, y: 10, w: 80, h: 80 } } });
  expect(created.ok).toBe(true); if (!created.ok) throw new Error(created.error.message);
  const review = created.data as { id: string };

  // 烧录：新证据含 burned.png；边框像素被标注覆盖（与纯红底不同），中心未被覆盖（保持红）。
  const burned = await tools.invoke('facet_review_burn', { evidenceId: saved.id });
  expect(burned.ok).toBe(true); if (!burned.ok) throw new Error(burned.error.message);
  const burnedRecord = await store.load((burned.data as { evidence: { id: string } }).evidence.id);
  const burnedPng = burnedRecord.assets.find(asset => asset.name === 'burned.png')!;
  expect(burnedPng.width).toBe(100);
  const center = await pixel(burnedPng.bytes, 50, 50);
  const edge = await pixel(burnedPng.bytes, 10, 50);
  expect(center).toEqual([200, 0, 0]);
  expect(edge).not.toEqual([200, 0, 0]);
  const manifest = JSON.parse(Buffer.from(burnedRecord.assets.find(asset => asset.name === 'burn.json')!.bytes).toString());
  expect(manifest).toMatchObject({ schema: 'facet.review-burn.v1', source: { evidenceId: saved.id }, pixelWidth: 100 });

  // 裁剪：rect(10,10,80,80)+padding 40 逻辑 → 钳制 [0,100]²，整图；小 padding 出局部。
  const cropped = await tools.invoke('facet_review_crop', { evidenceId: saved.id, reviewId: review.id, paddingLogical: 10 });
  expect(cropped.ok).toBe(true); if (!cropped.ok) throw new Error(cropped.error.message);
  expect(cropped.data).toMatchObject({ left: 0, top: 0, width: 100, height: 100 });
  const narrow = await tools.invoke('facet_review_crop', { evidenceId: saved.id, reviewId: review.id, paddingLogical: 0 });
  const cropRecord = await store.load((narrow.data as { evidence: { id: string } }).evidence.id);
  const cropPng = cropRecord.assets.find(asset => asset.name === 'crop.png')!;
  expect(narrow.data).toMatchObject({ left: 10, top: 10, width: 80, height: 80 });
  expect(cropPng.width).toBe(80);
  expect(await pixel(cropPng.bytes, 40, 40)).toEqual([200, 0, 0]);

  // 拒绝路径：无截图资产、无走查、比例不一致、跨证据走查。
  const noShot = await store.save(snapshot('noshot'), [], { title: '无截图' });
  await expect(tools.invoke('facet_review_burn', { evidenceId: noShot.id })).resolves.toMatchObject({ ok: false, error: { code: 'E_REVIEW_TARGET' } });
  const odd = await store.save(snapshot('odd', 100, 100), [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(100, 50, [0, 200, 0]), width: 100, height: 50 }], { title: '比例不符' });
  await tools.invoke('facet_review_create', { requestId: 'burn-odd', evidenceId: odd.id, text: '比例', shape: { kind: 'pin', point: { x: 50, y: 25 } } });
  await expect(tools.invoke('facet_review_burn', { evidenceId: odd.id })).resolves.toMatchObject({ ok: false, error: { code: 'E_BURN_RATIO' } });
  const other = await store.save(snapshot('other'), [{ name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(100, 100, [0, 0, 200]), width: 100, height: 100 }], { title: '另一证据' });
  await expect(tools.invoke('facet_review_crop', { evidenceId: other.id, reviewId: review.id })).resolves.toMatchObject({ ok: false, error: { code: 'E_REVIEW_TARGET' } });
}, 20000);

it('scales the overlay to a retina screenshot (2x) and bounds shapes', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-burn2x-')); roots.push(directory);
  const runtime = new Runtime('burn2x', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!; const tools = runtime.service(toolCatalog)!;
  // 逻辑 100x100、物理 200x200（scale=2）的截图。
  const snap = snapshot('retina');
  const asset: EvidenceAsset = { name: 'screen.png', mimeType: 'image/png', bytes: await solidPng(200, 200, [0, 200, 0]), width: 200, height: 200 };
  const saved = await store.save(snap, [asset], { title: '2x 证据' });
  await tools.invoke('facet_review_create', { requestId: 'burn-2x', evidenceId: saved.id, text: '锚点', shape: { kind: 'rect', rect: { x: 10, y: 10, w: 80, h: 80 } } });
  const burned = await tools.invoke('facet_review_burn', { evidenceId: saved.id });
  expect(burned.ok).toBe(true); if (!burned.ok) throw new Error(burned.error.message);
  const burnedRecord = await store.load((burned.data as { evidence: { id: string } }).evidence.id);
  const burnedPng = burnedRecord.assets.find(item => item.name === 'burned.png')!;
  expect(burnedPng.width).toBe(200);
  // 逻辑 (10,50) 的边框在物理像素为 (20,100)，被标注覆盖；中心 (100,100) 保持绿。
  expect(await pixel(burnedPng.bytes, 20, 100)).not.toEqual([0, 200, 0]);
  expect(await pixel(burnedPng.bytes, 100, 100)).toEqual([0, 200, 0]);
  // 形状外接框：pin 为点、arrow 为两端、freehand 为点集。
  expect(shapeBounds({ kind: 'pin', point: { x: 3, y: 4 } })).toEqual({ x: 3, y: 4, w: 0, h: 0 });
  expect(shapeBounds({ kind: 'arrow', from: { x: 10, y: 30 }, to: { x: 2, y: 5 } })).toEqual({ x: 2, y: 5, w: 8, h: 25 });
  expect(shapeBounds({ kind: 'freehand', points: [{ x: 1, y: 9 }, { x: 5, y: 2 }, { x: 3, y: 7 }] })).toEqual({ x: 1, y: 2, w: 4, h: 7 });
}, 20000);
