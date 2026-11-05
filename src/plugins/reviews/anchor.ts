import { reviews } from '../../contracts/reviews.js';
import { evidence } from '../../contracts/evidence.js';
import { toolCatalog } from '../../contracts/tools.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

/**
 * P18 录制时间锚：把一条走查关联到 facet_video_package 生成的视频证据与时刻。
 * 走查记录的 `ext['facet.recording']` 由本插件独占写入——工具不能伪造任意扩展命名空间，
 * 值的形状（视频证据存在、为视频包、时刻在时长内）由本插件在写入前校验。
 */
const SLOT = 'facet.recording';

export function reviewAnchorToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-review-anchor', title: '走查时间锚工具', description: '把走查关联到录制视频证据与时刻；锚即视频证据+atMs。', provides: [], requires: [toolCatalog, reviews, evidence],
    load: async () => {
      const media = await import('../../adapters/media/video-package.js').catch(() => null);
      return { activate(ctx) {
        const service = ctx.use(reviews); const store = ctx.use(evidence);
        if (!media) throw new FacetError('E_ANCHOR_UNAVAILABLE', 'Review anchoring requires the video package module');
        const id = { type: 'string', pattern: '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' };
        ctx.use(toolCatalog).register([
          { name: 'facet_review_anchor', description: '把一条走查锚定到录制视频证据的某一时刻（写入 ext.facet.recording：videoEvidenceId+atMs）。锚是关联声明，抽帧用 facet_video_frame；时刻须在视频时长内。', inputSchema: { type: 'object', properties: {
            id, revision: { type: 'integer', minimum: 1 }, videoEvidenceId: id, atMs: { type: 'integer', minimum: 0 }, note: { type: 'string', maxLength: 512 },
          }, required: ['id', 'revision', 'videoEvidenceId', 'atMs'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
          run: async a => {
            const record = await store.load(a.videoEvidenceId as string);
            const { manifest } = media.readVideoPackage(record);
            const atMs = a.atMs as number;
            if (atMs > manifest.durationMs) throw new FacetError('E_ANCHOR_TIME', `atMs ${atMs} exceeds video duration ${manifest.durationMs}ms`);
            const value: Record<string, unknown> = { videoEvidenceId: record.summary.id, atMs, ...(manifest.source.snapshotId ? { snapshotId: manifest.source.snapshotId } : {}), ...(typeof a.note === 'string' && a.note ? { note: a.note } : {}) };
            return service.setExtension(a.id as string, a.revision as number, SLOT, value);
          } },
          { name: 'facet_review_anchor_remove', description: '解除一条走查的时间锚（删除 ext.facet.recording 槽）。', inputSchema: { type: 'object', properties: { id, revision: { type: 'integer', minimum: 1 } }, required: ['id', 'revision'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
          run: async a => service.setExtension(a.id as string, a.revision as number, SLOT, null) },
        ], ctx.signal);
      } };
    },
  };
}
