import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { evidence, type EvidenceAsset } from '../../contracts/evidence.js';
import { toolCatalog } from '../../contracts/tools.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const MAX_MP4_BYTES = 64 * 1024 * 1024;

/**
 * 离线视频封装：把 facet_media_capture 归档的原始帧（JPEG/H.264）封装成 MP4 新证据。
 * ffmpeg 由受限执行器管理（取消/超时/卸载排空）；H.264 直通不重编码，JPEG 按采集时刻重编码。
 */
export function videoPackagePlugin(): PluginDefinition {
  return {
    id: 'builtin.video-package', title: '录制视频封装', description: '媒体证据帧 → MP4 自包含证据；依赖 ffmpeg（PATH 或 FACET_FFMPEG_BIN）。',
    provides: [], requires: [toolCatalog, evidence],
    load: async () => {
      const [{ PlatformProcesses }, media] = await Promise.all([import('../../adapters/platform/process.js'), import('../../adapters/media/video-package.js')]);
      return { activate(ctx) {
        const store = ctx.use(evidence);
        const processes = new PlatformProcesses(ctx.signal);
        ctx.effect('ffmpeg child processes', () => () => processes.drain());
        ctx.use(toolCatalog).register([{
          name: 'facet_video_package', description: '把 facet_media_capture 证据里的原始帧封装成 MP4 并保存为新证据（video.mp4 + package.json，复用原快照保持自包含）。H.264 直通 remux 不重编码；JPEG 按采集时刻重编码为 H.264。封装不修复丢帧/乱序；需要 ffmpeg。', inputSchema: { type: 'object', properties: {
            id: { type: 'string', pattern: '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' },
            fps: { type: 'integer', minimum: 1, maximum: 60 }, title: { type: 'string', maxLength: 256 },
          }, required: ['id'], additionalProperties: false },
          annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
          run: async (a, signal) => {
            const record = await store.load(a.id as string);
            const { index, assets } = media.parseMediaIndex(record);
            const fps = typeof a.fps === 'number' ? a.fps : 3;
            const codec = index.frames[0]!.codec;
            const directory = await mkdtemp(join(tmpdir(), 'facet-video-'));
            try {
              const ffmpeg = await media.findFfmpegBinary();
              const execute = processes.executor(AbortSignal.any([ctx.signal, ...(signal ? [signal] : [])]));
              const outputPath = join(directory, 'video.mp4');
              let durationMs: number;
              let durationSource: 'frame-timestamps' | 'frame-count';
              if (codec === 'h264') {
                const raw = join(directory, 'raw.h264');
                const chunks: Buffer[] = index.frames.map(frame => Buffer.from(assets.get(frame.asset)!.bytes));
                await writeFile(raw, Buffer.concat(chunks));
                await execute(ffmpeg, media.h264RemuxArgs(raw, fps, outputPath), 120000);
                durationMs = Math.round(index.frames.length / fps * 1000);
                durationSource = 'frame-count';
              } else {
                const entries: Array<{ path: string; receivedAt: string }> = [];
                for (let i = 0; i < index.frames.length; i++) {
                  const frame = index.frames[i]!;
                  const path = join(directory, frame.asset);
                  await writeFile(path, assets.get(frame.asset)!.bytes);
                  entries.push({ path, receivedAt: frame.receivedAt });
                }
                const concat = join(directory, 'concat.txt');
                await writeFile(concat, media.jpegConcat(entries), 'utf8');
                await execute(ffmpeg, media.jpegEncodeArgs(concat, outputPath), 120000);
                durationMs = Math.max(0, Date.parse(index.frames.at(-1)!.receivedAt) - Date.parse(index.frames[0]!.receivedAt));
                durationSource = 'frame-timestamps';
              }
              const bytes = await readFile(outputPath);
              if (!bytes.byteLength || bytes.byteLength > MAX_MP4_BYTES) throw new FacetError('E_VIDEO_OUTPUT', `MP4 output must be 1..${MAX_MP4_BYTES} bytes, got ${bytes.byteLength}`);
              const packageAsset: EvidenceAsset = { name: 'package.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify({
                schema: 'facet.video.v1', source: { evidenceId: record.summary.id, snapshotId: index.snapshotId },
                codec, fps, frames: index.frames.length, durationMs, durationSource,
                frameCodecs: [...new Set(index.frames.map(frame => frame.codec))],
                ...(index.frames[0]?.width !== undefined ? { width: index.frames[0]!.width } : {}),
                ...(index.frames[0]?.height !== undefined ? { height: index.frames[0]!.height } : {}),
              }, null, 2)) };
              const videoAsset: EvidenceAsset = { name: 'video.mp4', mimeType: 'video/mp4', bytes: new Uint8Array(bytes), capturedAt: index.frames.at(-1)!.receivedAt };
              const saved = await store.save(record.snapshot, [videoAsset, packageAsset], { ...(typeof a.title === 'string' && a.title ? { title: a.title } : { title: `视频封装 · ${record.summary.id.slice(0, 8)}` }) });
              return { evidence: saved, codec, fps, frames: index.frames.length, durationMs, durationSource };
            } finally {
              await rm(directory, { recursive: true, force: true }).catch(() => {});
            }
          },
        }], ctx.signal);
        ctx.use(toolCatalog).register([{
          name: 'facet_video_frame', description: '从 facet_video_package 生成的视频证据抽一帧，保存为新的自包含证据（frame.jpg + frame.json）。语义是 atMs 起首个可解码帧（ffmpeg seek 对齐帧时间戳，非显示时刻区间）；超时如实拒绝，不冒充片头帧。需要 ffmpeg。', inputSchema: { type: 'object', properties: {
            id: { type: 'string', pattern: '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' },
            atMs: { type: 'integer', minimum: 0 },
            title: { type: 'string', maxLength: 256 },
          }, required: ['id', 'atMs'], additionalProperties: false },
          annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
          run: async (a, signal) => {
            const record = await store.load(a.id as string);
            const { manifest, video } = media.readVideoPackage(record);
            const atMs = a.atMs as number;
            if (atMs > manifest.durationMs) throw new FacetError('E_VIDEO_FRAME', `atMs ${atMs} exceeds video duration ${manifest.durationMs}ms`);
            const directory = await mkdtemp(join(tmpdir(), 'facet-frame-'));
            try {
              const ffmpeg = await media.findFfmpegBinary();
              const execute = processes.executor(AbortSignal.any([ctx.signal, ...(signal ? [signal] : [])]));
              const input = join(directory, 'video.mp4');
              await writeFile(input, video.bytes);
              const output = join(directory, 'frame.jpg');
              await execute(ffmpeg, media.frameArgs(atMs, input, output), 60000);
              const bytes = await readFile(output).catch(() => null);
              if (!bytes || !bytes.byteLength || bytes.byteLength > 32 * 1024 * 1024 || bytes[0] !== 0xff || bytes[1] !== 0xd8) {
                throw new FacetError('E_VIDEO_FRAME', `No decodable frame at ${atMs}ms (静止流该时刻可能无帧)`);
              }
              const frameAsset: EvidenceAsset = { name: 'frame.jpg', mimeType: 'image/jpeg', bytes: new Uint8Array(bytes), capturedAt: record.summary.storedAt,
                ...(manifest.width !== undefined ? { width: manifest.width } : {}), ...(manifest.height !== undefined ? { height: manifest.height } : {}) };
              const manifestAsset: EvidenceAsset = { name: 'frame.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify({
                schema: 'facet.video-frame.v1', source: { evidenceId: record.summary.id, videoEvidenceId: manifest.source.evidenceId, snapshotId: manifest.source.snapshotId },
                atMs, ...(manifest.width !== undefined ? { width: manifest.width } : {}), ...(manifest.height !== undefined ? { height: manifest.height } : {}),
              }, null, 2)) };
              const saved = await store.save(record.snapshot, [frameAsset, manifestAsset], { ...(typeof a.title === 'string' && a.title ? { title: a.title } : { title: `视频帧 ${atMs}ms · ${record.summary.id.slice(0, 8)}` }) });
              return { evidence: saved, atMs, bytes: bytes.byteLength };
            } finally {
              await rm(directory, { recursive: true, force: true }).catch(() => {});
            }
          },
        }], ctx.signal);
      } };
    },
  };
}
