import { constants } from 'node:fs';
import { access, realpath } from 'node:fs/promises';
import { delimiter, join } from 'node:path';
import { FacetError } from '../../contracts/errors.js';
import type { EvidenceAsset, EvidenceRecord } from '../../contracts/evidence.js';

/** ffmpeg 定位：FACET_FFMPEG_BIN 显式指定，否则 PATH 上的 ffmpeg。 */
export async function findFfmpegBinary(): Promise<string> {
  const configured = process.env.FACET_FFMPEG_BIN;
  const candidates = configured ? [configured] : (process.env.PATH ?? '').split(delimiter).filter(Boolean).map(dir => join(dir, process.platform === 'win32' ? 'ffmpeg.exe' : 'ffmpeg'));
  for (const candidate of candidates) try { const file = await realpath(candidate); await access(file, constants.X_OK); return file; } catch (error) {
    if (configured) throw new FacetError('E_FFMPEG_BINARY', `FACET_FFMPEG_BIN is not executable: ${String(error)}`);
  }
  throw new FacetError('E_FFMPEG_MISSING', 'Video packaging requires ffmpeg on PATH or FACET_FFMPEG_BIN');
}

/**
 * 媒体证据帧 → MP4 封装（原 live-view recording-muxer 的命令构造语义）。
 *
 * H.264 原始帧直通 remux（`-c copy`，不重编码、不改变比特流）；JPEG 帧按各自采集时刻
 * 用 concat demuxer + vfr 重编码为 H.264（奇数尺寸 pad 到偶数，yuv420p 兼容播放器）。
 * 封装不修复丢帧/乱序，manifest 如实记录帧数与时间来源。
 */

export interface MediaFrameIndexEntry {
  codec: 'jpeg' | 'h264';
  receivedAt: string;
  bytes: number;
  asset: string;
  width?: number;
  height?: number;
}
export interface MediaIndex {
  schema: 'facet.media.v1';
  run?: Record<string, unknown>;
  snapshotId: string;
  snapshotCompletedAt?: string;
  frames: MediaFrameIndexEntry[];
}

export function parseMediaIndex(record: EvidenceRecord): { index: MediaIndex; assets: Map<string, EvidenceAsset> } {
  const asset = record.assets.find(item => item.name === 'media.json');
  if (!asset) throw new FacetError('E_MEDIA_INDEX', 'Evidence has no media.json; only facet_media_capture archives can be packaged');
  let parsed: unknown;
  try { parsed = JSON.parse(Buffer.from(asset.bytes).toString('utf8')); } catch { throw new FacetError('E_MEDIA_INDEX', 'media.json is not valid JSON'); }
  const index = parsed as MediaIndex;
  if (!index || typeof index !== 'object' || index.schema !== 'facet.media.v1' || !Array.isArray(index.frames) || !index.frames.length) {
    throw new FacetError('E_MEDIA_INDEX', 'Expected a facet.media.v1 index with at least one frame');
  }
  const assets = new Map(record.assets.map(item => [item.name, item]));
  for (const frame of index.frames) {
    if (frame.codec !== 'jpeg' && frame.codec !== 'h264') throw new FacetError('E_MEDIA_INDEX', 'Frame codec must be jpeg or h264');
    if (typeof frame.asset !== 'string' || !assets.has(frame.asset)) throw new FacetError('E_MEDIA_INDEX', `Frame asset missing: ${String(frame.asset)}`);
    if (typeof frame.receivedAt !== 'string' || !Number.isFinite(Date.parse(frame.receivedAt))) throw new FacetError('E_MEDIA_INDEX', 'Frame receivedAt must be a timestamp');
  }
  const codecs = new Set(index.frames.map(frame => frame.codec));
  if (codecs.size > 1) throw new FacetError('E_MEDIA_MIXED_CODEC', 'Mixed jpeg/h264 frames cannot be packaged into one video');
  return { index, assets };
}

/** H.264 直通 remux：不重编码。 */
export function h264RemuxArgs(rawPath: string, fps: number, outputPath: string): string[] {
  return ['-y', '-r', String(fps), '-f', 'h264', '-i', rawPath, '-c', 'copy', '-movflags', '+faststart', outputPath];
}

/**
 * JPEG concat 清单：每帧 `file` + `duration`（相邻采集时刻差，毫秒→秒）；末帧补一份 duration
 * （concat demuxer 的语义：最后一帧的时长由紧随的 duration 行决定）。
 */
export function jpegConcat(entries: ReadonlyArray<{ path: string; receivedAt: string }>): string {
  if (!entries.length) throw new FacetError('E_MEDIA_INDEX', 'No frames to package');
  const lines: string[] = [];
  for (let i = 0; i < entries.length; i++) {
    const current = Date.parse(entries[i]!.receivedAt);
    const next = i + 1 < entries.length ? Date.parse(entries[i + 1]!.receivedAt) : current;
    const duration = Math.max(0, (next - current) / 1000);
    lines.push(`file '${entries[i]!.path.replaceAll("'", "'\\''")}'`, `duration ${duration.toFixed(3)}`);
  }
  // 末帧时长：concat demuxer 需要重复最后一项才能给出真实的收尾时长。
  lines.push(`file '${entries.at(-1)!.path.replaceAll("'", "'\\''")}'`);
  return `${lines.join('\n')}\n`;
}

/** JPEG → H.264 重编码：按 concat duration 保持采集节奏（fps_mode vfr）；奇数尺寸 pad 到偶数（yuv420p 要求）。 */
export function jpegEncodeArgs(concatPath: string, outputPath: string): string[] {
  return ['-y', '-f', 'concat', '-safe', '0', '-i', concatPath, '-fps_mode', 'vfr', '-vf', 'pad=ceil(iw/2)*2:ceil(ih/2)*2', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', outputPath];
}

/**
 * 抽帧：`-ss` 置于输入前（MP4 有索引，先定位再顺序解码到该时刻）。时刻超出视频时长时
 * ffmpeg 不产帧，由调用方按 manifest.durationMs 提前拒绝并如实报告，不冒充片头帧。
 */
export function frameArgs(atMs: number, input: string, output: string): string[] {
  return ['-y', '-ss', (Math.max(0, atMs) / 1000).toFixed(3), '-i', input, '-frames:v', '1', output];
}

export interface VideoPackageManifest {
  schema: 'facet.video.v1';
  source: { evidenceId: string; snapshotId: string };
  codec: 'jpeg' | 'h264';
  fps: number;
  frames: number;
  durationMs: number;
  durationSource: 'frame-timestamps' | 'frame-count';
  frameCodecs: string[];
  width?: number;
  height?: number;
}

/** 读取视频证据的 package.json 与 video.mp4 资产；缺任一明确拒绝。 */
export function readVideoPackage(record: EvidenceRecord): { manifest: VideoPackageManifest; video: EvidenceAsset } {
  const manifestAsset = record.assets.find(item => item.name === 'package.json');
  const video = record.assets.find(item => item.name === 'video.mp4');
  if (!manifestAsset || !video) throw new FacetError('E_VIDEO_PACKAGE', 'Expected a video package evidence (video.mp4 + package.json) from facet_video_package');
  let manifest: VideoPackageManifest;
  try { manifest = JSON.parse(Buffer.from(manifestAsset.bytes).toString('utf8')) as VideoPackageManifest; } catch { throw new FacetError('E_VIDEO_PACKAGE', 'package.json is not valid JSON'); }
  if (manifest.schema !== 'facet.video.v1') throw new FacetError('E_VIDEO_PACKAGE', 'Unsupported package schema');
  return { manifest, video };
}
