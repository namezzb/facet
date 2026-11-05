import { inspection, designTokens } from '../../contracts/inspection.js';
import { evidence } from '../../contracts/evidence.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
const string = { type: 'string', minLength: 1 };
export function inspectionToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-inspection', title: '离线分析工具', description: 'CLI/MCP 读取同一证据库。', provides: [], requires: [toolCatalog, evidence, inspection],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(inspection); const store = ctx.use(evidence);
      const definitions: ToolDefinition[] = (['spacing', 'associated', 'visual'] as const).map(method => ({
        name: `facet_${method}`, description: `离线 ${method} 分析，保留未知值与来源。`, inputSchema: { type: 'object', properties: { id: string, ref: string }, required: ['id', 'ref'], additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async a => service[method]((await store.load(a.id as string)).snapshot, a.ref as string),
      }));
      definitions.push({ name: 'facet_diff', description: '比较同一目标的两份快照，标明身份匹配依据与变更字段。', inputSchema: { type: 'object', properties: { before: string, after: string }, required: ['before', 'after'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async a => service.diff((await store.load(a.before as string)).snapshot, (await store.load(a.after as string)).snapshot) });
      ctx.use(toolCatalog).register(definitions, ctx.signal);
    } }),
  };
}
export function tokenToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-tokens', title: '设计 Token 工具', description: '离线匹配外部提供的 Token catalog。', provides: [], requires: [toolCatalog, evidence, designTokens],
    load: async () => ({ activate(ctx) { const service = ctx.use(designTokens); const store = ctx.use(evidence);
      ctx.use(toolCatalog).register([{ name: 'facet_design_tokens', description: '以传入 catalog 分析快照，返回模式、候选、归属及覆盖率；值相同不冒充运行时绑定。',
        inputSchema: { type: 'object', properties: { id: string, catalog: { type: 'object' }, axes: { type: 'object', additionalProperties: { type: 'string' } }, windowWidthDp: { type: 'number', exclusiveMinimum: 0 } }, required: ['id', 'catalog'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        run: async a => service.evaluate((await store.load(a.id as string)).snapshot, a.catalog, { ...(a.axes ? { axes: a.axes as Record<string, string> } : {}), ...(typeof a.windowWidthDp === 'number' ? { windowWidthDp: a.windowWidthDp } : {}) }),
      }], ctx.signal);
    } }),
  };
}
