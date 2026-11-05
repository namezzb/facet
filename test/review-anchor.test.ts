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

function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [] }] },
    { id, sessionId: 'fixture', mode: 'minimal', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}

/** 直接构造一个视频包证据（package.json + video.mp4），无需 ffmpeg。 */
function videoPackageAssets(durationMs: number, snapshotId: string): EvidenceAsset[] {
  const manifest = { schema: 'facet.video.v1', source: { evidenceId: 'seed', snapshotId }, codec: 'jpeg', fps: 3, frames: 3, durationMs, durationSource: 'frame-timestamps' as const, frameCodecs: ['jpeg'] };
  return [
    { name: 'video.mp4', mimeType: 'video/mp4', bytes: new Uint8Array([0, 0, 0, 24, 102, 116, 121, 112]) },
    { name: 'package.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify(manifest)) },
  ];
}

it('anchors a review to a video evidence moment and validates the bounds', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'facet-anchor-')); roots.push(directory);
  const runtime = new Runtime('anchor-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!; const tools = runtime.service(toolCatalog)!;
  const frameSnapshot = snapshot('frame');
  const reviewSnapshot = snapshot('review');
  const video = await store.save(frameSnapshot, videoPackageAssets(800, frameSnapshot.id), { title: '视频证据' });
  const saved = await store.save(reviewSnapshot, [], { title: '走查证据' });
  const created = await tools.invoke('facet_review_create', { requestId: 'anchor-1', evidenceId: saved.id, text: '此处的动画卡顿', shape: { kind: 'pin', point: { x: 100, y: 200 } } });
  expect(created.ok).toBe(true); if (!created.ok) throw new Error(created.error.message);
  const review = created.data as { id: string; revision: number };

  // atMs 超出视频时长 → 拒绝；非视频证据 → 拒绝。
  await expect(tools.invoke('facet_review_anchor', { id: review.id, revision: review.revision, videoEvidenceId: video.id, atMs: 900 })).resolves.toMatchObject({ ok: false, error: { code: 'E_ANCHOR_TIME' } });
  await expect(tools.invoke('facet_review_anchor', { id: review.id, revision: review.revision, videoEvidenceId: saved.id, atMs: 100 })).resolves.toMatchObject({ ok: false, error: { code: 'E_VIDEO_PACKAGE' } });

  // 合法锚写入扩展槽；revision 递增。
  const anchored = await tools.invoke('facet_review_anchor', { id: review.id, revision: review.revision, videoEvidenceId: video.id, atMs: 600, note: '动画第二帧' });
  expect(anchored.ok).toBe(true); if (!anchored.ok) throw new Error(anchored.error.message);
  expect(anchored.data).toMatchObject({ ext: { 'facet.recording': { videoEvidenceId: video.id, atMs: 600, note: '动画第二帧', snapshotId: frameSnapshot.id } } });

  // 旧 revision 写锚被冲突拒绝；读取与移除。
  await expect(tools.invoke('facet_review_anchor', { id: review.id, revision: review.revision, videoEvidenceId: video.id, atMs: 100 })).resolves.toMatchObject({ ok: false, error: { code: 'E_REVIEW_CONFLICT' } });
  const got = await tools.invoke('facet_review_get', { id: review.id });
  expect((got.data as { ext: Record<string, unknown> }).ext['facet.recording']).toMatchObject({ atMs: 600 });
  const removed = await tools.invoke('facet_review_anchor_remove', { id: review.id, revision: (anchored.data as { revision: number }).revision });
  expect((removed.data as { ext: Record<string, unknown> }).ext).toEqual({});
  const finalGet = await tools.invoke('facet_review_get', { id: review.id });
  expect(finalGet.data).toMatchObject({ ext: {} });
}, 10000);
