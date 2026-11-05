import { reviews, type ReviewDraft, type ReviewChange, type ReviewStatus } from '../../contracts/reviews.js';
import { FacetError } from '../../contracts/errors.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
const id = { type: 'string', pattern: '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' };
const text = { type: 'string', minLength: 1, maxLength: 8192 };
const statuses = ['open', 'fixed-pending-review', 'verified', 'closed', 'rejected'];
const geometry = { shape: { type: 'object' }, style: { type: 'object' }, nodes: { type: 'array', maxItems: 16, items: { type: 'object', properties: { ref: { type: 'string', minLength: 1, maxLength: 512 }, role: { enum: ['subject', 'reference'] } }, required: ['ref', 'role'], additionalProperties: false } }, scope: { enum: ['node', 'area'] }, measurements: { type: 'array', maxItems: 100, items: { type: 'object' } } };
function tool(name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = false, destructive = false): ToolDefinition {
  return { name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false }, annotations: { readOnlyHint: !write, destructiveHint: destructive, openWorldHint: false }, run };
}
export function reviewToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-reviews', title: '走查工具', description: 'Agent/CLI 离线标注与证据交付。', provides: [], requires: [toolCatalog, reviews],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(reviews);
      ctx.use(toolCatalog).register([
        tool('facet_review_list', '列出走查、评论、状态与证据是否缺失。结论、执行态和 stale 分开。', { evidenceId: id, status: { type: 'array', items: { enum: statuses } } }, [], a => service.list(a as { evidenceId?: string; status?: ReviewStatus[] })),
        tool('facet_review_get', '读取一条完整走查及当前 revision。', { id }, ['id'], a => service.get(a.id as string)),
        tool('facet_review_create', '对已保存证据创建标注并固定证据。六种形状使用快照逻辑坐标；自动绑定是几何建议，不是可点击性结论。requestId 用于创建去重。', { requestId: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,96}$' }, evidenceId: id, text, type: { enum: ['bug', 'change_request', 'question', 'note'] }, ...geometry }, ['requestId', 'evidenceId', 'text', 'shape'], a => service.create(a as unknown as ReviewDraft, 'agent'), true),
        tool('facet_review_change', '修改标注/评论/状态，必须携带当前 revision；冲突拒绝。此入口固定为 agent，只能将结论置 open/fixed-pending-review；可以记录复验的声明与证据，不能替代人工终审。', { id, revision: { type: 'integer', minimum: 1 }, change: { oneOf: [
          { type: 'object', properties: { kind: { const: 'edit' }, text, ...geometry }, required: ['kind'], additionalProperties: false },
          { type: 'object', properties: { kind: { const: 'comment' }, text }, required: ['kind', 'text'], additionalProperties: false },
          { type: 'object', properties: { kind: { const: 'status' }, status: { enum: statuses }, execution: { enum: ['idle', 'submitted', 'failed'] }, stale: { type: 'boolean' }, note: { type: 'string', maxLength: 8192 }, verification: { type: 'object', properties: { evidenceId: id, outcome: { enum: ['passed', 'failed', 'inconclusive'] }, method: { enum: ['agent-observed', 'user-confirmed', 'test-run', 'manual'] }, note: text }, required: ['evidenceId', 'outcome', 'method', 'note'], additionalProperties: false } }, required: ['kind'], additionalProperties: false },
        ] } }, ['id', 'revision', 'change'], a => service.change(a.id as string, a.revision as number, a.change as ReviewChange, 'agent'), true),
        tool('facet_review_remove', '显式删除走查；原证据继续保留和固定，可另行管理。', { id, revision: { type: 'integer', minimum: 1 } }, ['id', 'revision'], a => service.remove(a.id as string, a.revision as number).then(() => ({ removed: a.id })), true, true),
        tool('facet_review_overlay', '输出当前证据的 SVG 标注层，使用 screen-logical 坐标；这是独立覆盖层，未将标注烧入截图。', { evidenceId: id }, ['evidenceId'], a => service.overlay(a.evidenceId as string)),
        tool('facet_review_export', '导出走查、评论、原始/复验证据 ZIP 和 SVG 覆盖层；最多 100 条/8 份证据/64 MiB。普通 evidence_export 不含本走查库。', { ids: { type: 'array', minItems: 1, maxItems: 100, uniqueItems: true, items: id } }, ['ids'], async a => ({ mimeType: 'application/zip', base64: Buffer.from(await service.export(a.ids as string[])).toString('base64') })),
        tool('facet_review_import', '导入走查包，按原始 store/id 去重，保留已有本地修改。导入结论标记 imported，属于来源声明，不代表本机已复核。跨存储失败可能留下固定证据，错误会携带已导入 ID。', { base64: { type: 'string', minLength: 1, maxLength: 89478488 } }, ['base64'], a => {
          const bytes = Buffer.from(a.base64 as string, 'base64');
          if (bytes.toString('base64') !== a.base64 || bytes.length > 64 * 1024 * 1024) throw new FacetError('E_REVIEW_INPUT', 'Expected canonical base64 <= 64 MiB');
          return service.import(bytes);
        }, true),
      ], ctx.signal);
    } }),
  };
}
