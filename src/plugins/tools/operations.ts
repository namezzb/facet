import { builtinGuides, maintenance } from '../../contracts/operations.js';
import { FacetError } from '../../contracts/errors.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
export function operationsToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-operations', title: '运维工具', description: '指南、备份与恢复暂存。', provides: [], requires: [toolCatalog, builtinGuides, maintenance], load: async () => ({ activate(ctx) { const guides = ctx.use(builtinGuides); const ops = ctx.use(maintenance); ctx.use(toolCatalog).register([
    { name: 'facet_guides', description: '列出随 Facet 版本交付的内置指南。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: () => guides.list() },
    { name: 'facet_guide_read', description: '按精确 id 读取内置指南 SKILL.md。', inputSchema: { type: 'object', properties: { id: { type: 'string', pattern: '^[a-z0-9-]+$' } }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: input => guides.read(input.id as string) },
    { name: 'facet_maintenance_backup', description: '导出当前 profile 数据目录的自包含备份 ZIP（不含锁、运行日志和外部密钥），最大 64 MiB。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async () => { const { bytes, ...metadata } = await ops.backup(); return { ...metadata, mimeType: 'application/zip', base64: Buffer.from(bytes).toString('base64') }; } },
    { name: 'facet_maintenance_stage_restore', description: '校验备份并展开到同磁盘隔离暂存目录；不会覆盖当前运行数据。停服务后由维护者检查 RESTORE.json 再切换。', inputSchema: { type: 'object', properties: { base64: { type: 'string', minLength: 1, maxLength: 89478488 } }, required: ['base64'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false }, run: async input => { const bytes = Buffer.from(input.base64 as string, 'base64'); if (bytes.toString('base64') !== input.base64) throw new FacetError('E_MAINTENANCE_ARCHIVE', 'Expected canonical base64'); return ops.stageRestore(bytes); } },
  ], ctx.signal); } }) };
}
