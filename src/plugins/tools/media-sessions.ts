import { mediaSessions } from '../../contracts/media-sessions.js';
import { sdkConnection } from '../../contracts/sdk.js';
import type { MediaRequest } from '../../contracts/streams.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function mediaSessionToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-media-sessions', title: '轮询媒体工具', description: '启动、轮询和停止有界音视频/触点会话。', provides: [], requires: [toolCatalog, mediaSessions, sdkConnection],
    load: async () => ({ activate(ctx) { const service = ctx.use(mediaSessions); const sdk = ctx.use(sdkConnection); ctx.use(toolCatalog).register([
      { name: 'facet_media_session_start', description: '启动最长 60 秒的轮询媒体会话；保留 JPEG/H.264/Opus 帧及 SDK 触点事件，需 task/lease。', inputSchema: { type: 'object', properties: { task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, durationMs: { type: 'integer', minimum: 100, maximum: 60000 }, maxFrames: { type: 'integer', minimum: 1, maximum: 240 }, maxBytes: { type: 'integer', minimum: 1, maximum: 67108864 }, configuration: { type: 'object' } }, required: ['task', 'lease', 'durationMs'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: input => service.start({ ...input, sessionId: typeof input.sessionId === 'string' ? input.sessionId : sdk.describe().sessionId, configuration: { codec: 'jpeg', fps: 10, quality: 70, maxSize: 1280, ...(input.configuration as object | undefined) } } as unknown as MediaRequest & { maxFrames?: number; maxBytes?: number }) },
      { name: 'facet_media_session_poll', description: '按游标读取媒体元数据、触点事件；includeData 时帧以 base64 返回且单次最多 8 MiB。', inputSchema: { type: 'object', properties: { id: { type: 'string' }, after: { type: 'integer', minimum: 0 }, limit: { type: 'integer', minimum: 1, maximum: 120 }, includeData: { type: 'boolean' } }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: input => service.poll(input.id as string, { ...(typeof input.after === 'number' ? { after: input.after } : {}), ...(typeof input.limit === 'number' ? { limit: input.limit } : {}), includeData: input.includeData === true }) },
      { name: 'facet_media_session_stop', description: '停止媒体会话并等待原生 stopLiveView 收口。', inputSchema: { type: 'object', properties: { id: { type: 'string' } }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false }, run: input => service.stop(input.id as string) },
      { name: 'facet_media_sessions', description: '列出当前进程保留的媒体会话。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: () => service.list() },
    ], ctx.signal); } }),
  };
}
