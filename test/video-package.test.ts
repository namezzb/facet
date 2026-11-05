import { execFile } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { promisify } from 'node:util';
import { afterEach, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { agentProfile } from '../src/profiles.js';
import { evidence, type EvidenceAsset } from '../src/contracts/evidence.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';
import { h264RemuxArgs, jpegConcat, jpegEncodeArgs, parseMediaIndex } from '../src/adapters/media/video-package.js';

const run = promisify(execFile);
const roots: string[] = []; const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0).reverse()) await host.stop(); for (const dir of roots.splice(0)) await rm(dir, { recursive: true, force: true }); });

async function ffmpegAvailable(): Promise<string | null> { try { return await run('ffmpeg', ['-version'], { timeout: 5000 }); } catch { return null; } }

function snapshot(id: string) {
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [] }] },
    { id, sessionId: 'fixture', mode: 'minimal', startedAt: '2026-11-05T00:00:00Z', completedAt: '2026-11-05T00:00:01Z', identity: { deviceType: 'ios', stableDeviceId: 'fixture', appBundleId: 'fixture', screenWidth: 400, screenHeight: 800, screenScale: 1 } });
}

function mediaAssets(frames: Array<{ asset: string; bytes: Buffer; receivedAt: string; codec: 'jpeg' | 'h264'; width?: number; height?: number }>, snapshotId: string): EvidenceAsset[] {
  const assets: EvidenceAsset[] = frames.map(frame => ({
    name: frame.asset, mimeType: frame.codec === 'jpeg' ? 'image/jpeg' : 'application/octet-stream', bytes: new Uint8Array(frame.bytes), capturedAt: frame.receivedAt,
    ...(frame.width !== undefined ? { width: frame.width } : {}), ...(frame.height !== undefined ? { height: frame.height } : {}),
  }));
  assets.push({ name: 'media.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify({
    schema: 'facet.media.v1', snapshotId, snapshotCompletedAt: '2026-11-05T00:00:01Z',
    frames: frames.map(frame => ({ codec: frame.codec, receivedAt: frame.receivedAt, bytes: frame.bytes.byteLength, asset: frame.asset, ...(frame.width !== undefined ? { width: frame.width } : {}), ...(frame.height !== undefined ? { height: frame.height } : {}) })),
  })) });
  return assets;
}

it('builds ffmpeg argv and concat manifests with frame pacing', () => {
  expect(h264RemuxArgs('/tmp/raw.h264', 3, '/tmp/out.mp4')).toEqual(['-y', '-r', '3', '-f', 'h264', '-i', '/tmp/raw.h264', '-c', 'copy', '-movflags', '+faststart', '/tmp/out.mp4']);
  expect(jpegEncodeArgs('/tmp/concat.txt', '/tmp/out.mp4')).toEqual(['-y', '-f', 'concat', '-safe', '0', '-i', '/tmp/concat.txt', '-fps_mode', 'vfr', '-vf', 'pad=ceil(iw/2)*2:ceil(ih/2)*2', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', '/tmp/out.mp4']);
  const concat = jpegConcat([
    { path: '/tmp/frame-0001.jpg', receivedAt: '2026-11-05T00:00:00.000Z' },
    { path: '/tmp/frame-0002.jpg', receivedAt: '2026-11-05T00:00:00.400Z' },
    { path: "/tmp/quo'te.jpg", receivedAt: '2026-11-05T00:00:00.900Z' },
  ]);
  expect(concat).toBe([
    "file '/tmp/frame-0001.jpg'", 'duration 0.400',
    "file '/tmp/frame-0002.jpg'", 'duration 0.500',
    "file '/tmp/quo'\\''te.jpg'", 'duration 0.000',
    "file '/tmp/quo'\\''te.jpg'",
  ].join('\n') + '\n');

  // 索引校验：缺 media.json / 混合 codec / 缺资产。
  const record = { summary: { assets: [] }, snapshot: snapshot('s'), assets: [] } as never;
  expect(() => parseMediaIndex(record)).toThrow('media.json');
  const mixed = { summary: { assets: [] }, snapshot: snapshot('s'), assets: mediaAssets([
    { asset: 'frame-0001.jpg', bytes: Buffer.from('a'), receivedAt: '2026-11-05T00:00:00Z', codec: 'jpeg' },
    { asset: 'frame-0002.h264', bytes: Buffer.from('b'), receivedAt: '2026-11-05T00:00:01Z', codec: 'h264' },
  ], 's') } as never;
  expect(() => parseMediaIndex(mixed)).toThrow('Mixed');
});

it('packages real JPEG frames into a playable MP4 evidence (local ffmpeg)', { timeout: 60000 }, async () => {
  if (!await ffmpegAvailable()) return; // 无 ffmpeg 的环境只跑命令级测试。
  const work = await mkdtemp(join(tmpdir(), 'facet-video-src-')); roots.push(work);
  const base = '2026-11-05T00:00:00.000Z';
  const frames: Array<{ asset: string; bytes: Buffer; receivedAt: string; codec: 'jpeg' | 'h264'; width?: number; height?: number }> = [];
  for (const [i, color] of ['red', 'green', 'blue'].entries()) {
    const file = join(work, `frame-${i}.jpg`);
    await run('ffmpeg', ['-y', '-f', 'lavfi', '-i', `color=${color}:s=64x64:d=1`, '-frames:v', '1', file], { timeout: 15000 });
    frames.push({ asset: `frame-${String(i + 1).padStart(4, '0')}.jpg`, bytes: await (await import('node:fs/promises')).readFile(file), receivedAt: new Date(Date.parse(base) + i * 400).toISOString(), codec: 'jpeg', width: 64, height: 64 });
  }
  const directory = await mkdtemp(join(tmpdir(), 'facet-video-evidence-')); roots.push(directory);
  const runtime = new Runtime('video-fixture', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!;
  const snapshotId = snapshot('media');
  const saved = await store.save(snapshotId, mediaAssets(frames, snapshotId.id), { title: '帧证据' });
  const result = await runtime.service(toolCatalog)!.invoke('facet_video_package', { id: saved.id });
  expect(result.ok).toBe(true); if (!result.ok) throw new Error(result.error.message);
  expect(result.data).toMatchObject({ codec: 'jpeg', fps: 3, frames: 3, durationMs: 800, durationSource: 'frame-timestamps' });
  const packaged = await store.load((result.data as { evidence: { id: string } }).evidence.id);
  const video = packaged.assets.find(asset => asset.name === 'video.mp4')!;
  expect(video.mimeType).toBe('video/mp4');
  expect(video.bytes.byteLength).toBeGreaterThan(500);
  // MP4 自描述 box + 可完整解码（ffmpeg 二次运行到 null sink）。
  expect(Buffer.from(video.bytes.slice(4, 8)).toString('ascii')).toBe('ftyp');
  const verify = join(work, 'verify.mp4');
  await (await import('node:fs/promises')).writeFile(verify, video.bytes);
  await run('ffmpeg', ['-y', '-i', verify, '-f', 'null', '-'], { timeout: 15000 });
  const manifest = JSON.parse(Buffer.from(packaged.assets.find(asset => asset.name === 'package.json')!.bytes).toString());
  expect(manifest).toMatchObject({ schema: 'facet.video.v1', codec: 'jpeg', frames: 3, durationMs: 800, source: { snapshotId: snapshotId.id } });
});

it('remuxes a real H.264 elementary stream without re-encoding (local ffmpeg)', { timeout: 60000 }, async () => {
  if (!await ffmpegAvailable()) return;
  const work = await mkdtemp(join(tmpdir(), 'facet-video-h264-')); roots.push(work);
  const raw = join(work, 'raw.h264');
  await run('ffmpeg', ['-y', '-f', 'lavfi', '-i', 'testsrc=size=96x64:rate=5', '-frames:v', '10', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-f', 'h264', raw], { timeout: 15000 });
  const { readFile } = await import('node:fs/promises');
  const bytes = await readFile(raw);
  const directory = await mkdtemp(join(tmpdir(), 'facet-video-evidence2-')); roots.push(directory);
  const runtime = new Runtime('video-h264', agentProfile({ directory })); hosts.push(runtime);
  await runtime.start();
  const store = runtime.service(evidence)!;
  const snapshotId = snapshot('media-h264');
  const saved = await store.save(snapshotId, mediaAssets([
    { asset: 'frame-0001.h264', bytes, receivedAt: '2026-11-05T00:00:00.000Z', codec: 'h264' },
  ], snapshotId.id), { title: 'H264 证据' });
  const result = await runtime.service(toolCatalog)!.invoke('facet_video_package', { id: saved.id, fps: 5 });
  expect(result.ok).toBe(true); if (!result.ok) throw new Error(result.error.message);
  expect(result.data).toMatchObject({ codec: 'h264', fps: 5, frames: 1, durationMs: 200, durationSource: 'frame-count' });
  const packaged = await store.load((result.data as { evidence: { id: string } }).evidence.id);
  const video = packaged.assets.find(asset => asset.name === 'video.mp4')!;
  expect(Buffer.from(video.bytes.slice(4, 8)).toString('ascii')).toBe('ftyp');
  const verify = join(work, 'verify.mp4');
  await readFile; await (await import('node:fs/promises')).writeFile(verify, video.bytes);
  await run('ffmpeg', ['-y', '-i', verify, '-f', 'null', '-'], { timeout: 15000 });
});
