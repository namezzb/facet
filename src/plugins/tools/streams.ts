import { evidence, type EvidenceAsset } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import { mediaCapture } from '../../contracts/media.js';
import { observations } from '../../contracts/observation.js';
import { sdkConnection } from '../../contracts/sdk.js';
import { recentEvents, type MediaRequest } from '../../contracts/streams.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function eventsToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-events', title: 'SDK 事件工具', description: '会话内有界事件缓冲与游标。', provides: [], requires: [toolCatalog, recentEvents],
    load: async () => ({ activate(ctx) {
      const events = ctx.use(recentEvents);
      ctx.use(toolCatalog).register([{
        name: 'facet_events', description: '读取当前连接收到的 SDK 事件，最多保留 512 条/2 MiB，单条 256 KiB。排除媒体帧；不启动 console 捕获。游标只属于本次 session，短生命周期 CLI 可能为空。',
        inputSchema: { type: 'object', properties: { after: { type: 'integer', minimum: 0 }, limit: { type: 'integer', minimum: 1, maximum: 512 }, names: { type: 'array', maxItems: 64, items: { type: 'string' } } }, additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: a => events.recent(a),
      }], ctx.signal);
    } }),
  };
}

export function mediaToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-media', title: '媒体证据工具', description: '租约保护的短时帧采集，保存真实树和独立时间线。', provides: [], requires: [toolCatalog, mediaCapture, sdkConnection, observations, evidence],
    load: async () => ({ activate(ctx) {
      const media = ctx.use(mediaCapture); const sdk = ctx.use(sdkConnection); const observe = ctx.use(observations); const store = ctx.use(evidence);
      ctx.use(toolCatalog).register([{
        name: 'facet_media_capture', description: '受控启动/停止 SDK app-render 流，采集 JPEG/H.264 原始帧并归档到 evidence；需 task/lease，lease 覆盖采集加 5 秒清理。最多 30 帧/16 MiB/60 秒；长采集需提高调用 timeout。树先采、帧后采，非原子快照；音频仅解析收到的原生帧。unknown 不自动重试。',
        inputSchema: { type: 'object', properties: {
          task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, title: { type: 'string', maxLength: 256 },
          durationMs: { type: 'integer', minimum: 100, maximum: 60000 }, maxFrames: { type: 'integer', minimum: 1, maximum: 30 }, maxBytes: { type: 'integer', minimum: 1, maximum: 16777216 },
          configuration: { type: 'object', properties: { codec: { enum: ['jpeg', 'h264'] }, fps: { type: 'integer', minimum: 1, maximum: 60 }, quality: { type: 'integer', minimum: 1, maximum: 100 }, maxSize: { type: 'integer', minimum: 0, maximum: 7680 }, bitrate: { type: 'integer', minimum: 250000, maximum: 20000000 }, keyframeInterval: { type: 'integer', minimum: 1, maximum: 300 } }, additionalProperties: false },
        }, required: ['task', 'lease'], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
        async run(a, signal) {
          const sessionId = typeof a.sessionId === 'string' ? a.sessionId : sdk.describe().sessionId;
          const snapshot = await observe.capture({ mode: 'minimal', signal });
          if (snapshot.sessionId !== sessionId) throw new FacetError('E_SESSION_CHANGED', 'Observation and media must belong to the same SDK session');
          const request = { ...a, sessionId, durationMs: a.durationMs ?? 2000, configuration: { codec: 'jpeg', fps: 3, quality: 75, maxSize: 1280, ...(a.configuration as object | undefined) } } as unknown as MediaRequest & { maxFrames?: number; maxBytes?: number };
          const result = await media.capture(request, { signal });
          const assets: EvidenceAsset[] = result.frames.map((frame, i) => ({
            name: `frame-${String(i + 1).padStart(4, '0')}.${frame.codec === 'jpeg' ? 'jpg' : frame.codec}`,
            mimeType: frame.codec === 'jpeg' ? 'image/jpeg' : 'application/octet-stream', bytes: frame.bytes, capturedAt: frame.receivedAt,
            ...(frame.width !== undefined ? { width: frame.width } : {}), ...(frame.height !== undefined ? { height: frame.height } : {}),
          }));
          const { frames, ...summary } = result;
          const index = { schema: 'facet.media.v1', ...summary, snapshotId: snapshot.id, snapshotCompletedAt: snapshot.completedAt,
            frames: frames.map(({ bytes, ...frame }, i) => ({ ...frame, bytes: bytes.byteLength, asset: assets[i]!.name })) };
          assets.push({ name: 'media.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify(index)), capturedAt: result.run.completedAt });
          // Cancellation after dispatch must not discard the run receipt or partial frames.
          try {
            const saved = await store.save(snapshot, assets, { ...(typeof a.title === 'string' ? { title: a.title } : {}) });
            return { ...summary, frames: frames.length, evidence: saved };
          } catch (error) {
            return { ...summary, frames: frames.length, evidence: null, archiveError: error instanceof Error ? error.message : String(error) };
          }
        },
      }], ctx.signal);
    } }),
  };
}
