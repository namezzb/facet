import { canvases, type CanvasOperation } from '../../contracts/canvas.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const id = { type: 'string', pattern: '^[0-9a-f-]{36}$' };
const tool = (name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = false, destructive = false): ToolDefinition => ({
  name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false },
  annotations: { readOnlyHint: !write, destructiveHint: destructive, openWorldHint: false }, run,
});
export function canvasToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-canvases', title: '画布工具', description: 'Agent/CLI 编排泳道、设备槽和证据。', provides: [], requires: [toolCatalog, canvases],
    load: async () => ({ activate(ctx) { const service = ctx.use(canvases); ctx.use(toolCatalog).register([
      tool('facet_canvas_list', '列出持久世界画布及泳道/设备/证据数量。', {}, [], () => service.list()),
      tool('facet_canvas_get', '读取一张画布及当前 revision。', { id }, ['id'], input => service.get(input.id as string)),
      tool('facet_canvas_create', '创建画布；证据仍归证据库所有。', { name: { type: 'string', maxLength: 256 } }, [], input => service.create(input as { name?: string }), true),
      tool('facet_canvas_apply', '按 revision 原子应用画布 op；operationId 支持有界重试去重。order 使用小写分数索引。', { id, revision: { type: 'integer', minimum: 1 }, operations: { type: 'array', minItems: 1, maxItems: 200, items: { type: 'object' } } }, ['id', 'revision', 'operations'], input => service.apply(input.id as string, input.revision as number, input.operations as CanvasOperation[]), true),
      tool('facet_canvas_remove', '删除画布文档，不删除其中引用的证据。', { id, revision: { type: 'integer', minimum: 1 } }, ['id', 'revision'], input => service.remove(input.id as string, input.revision as number).then(() => ({ removed: input.id })), true, true),
    ], ctx.signal); } }),
  };
}
