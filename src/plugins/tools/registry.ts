import { externalPlugins, pluginRegistry } from '../../contracts/plugin-registry.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const id = { type: 'string', pattern: '^external\\.[a-z][a-z0-9-]{0,63}$' };
const note = { type: 'string', maxLength: 256 };

export function pluginRegistryToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-plugin-registry', title: '插件登记工具', description: '外部插件目录的登记/审批/启用/回滚/装载。', provides: [], requires: [toolCatalog, pluginRegistry, externalPlugins],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(pluginRegistry); const loader = ctx.use(externalPlugins);
      ctx.use(toolCatalog).register([
        { name: 'facet_plugin_list', description: '列出已登记的外部插件与审批/启用状态。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async () => service.list() },
        { name: 'facet_plugin_get', description: '读取一条登记记录（含版本历史）。', inputSchema: { type: 'object', properties: { id }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: async a => service.get(a.id as string) },
        { name: 'facet_plugin_register', description: '登记一个本地插件目录为当前版本（登记不装载）。同 id 新版本视为升级并清空审批，旧版本入历史供回滚；同版本同路径幂等。', inputSchema: { type: 'object', properties: { id, version: { type: 'string', pattern: '^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$' }, path: { type: 'string', minLength: 1, maxLength: 4096 }, note }, required: ['id', 'version', 'path'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: async a => service.register(a as { id: string; version: string; path: string; note?: string }) },
        { name: 'facet_plugin_approve', description: '审批一条登记（升级/回滚后需要重新审批才能启用）。', inputSchema: { type: 'object', properties: { id, note }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: async a => service.approve(a.id as string, a.note as string | undefined) },
        { name: 'facet_plugin_enable', description: '启用或停用一条已审批的登记。', inputSchema: { type: 'object', properties: { id, enabled: { type: 'boolean' } }, required: ['id', 'enabled'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: async a => service.setEnabled(a.id as string, a.enabled as boolean) },
        { name: 'facet_plugin_rollback', description: '回滚到上一登记版本；无历史或旧目录已不存在时明确拒绝。回滚后需重新审批。', inputSchema: { type: 'object', properties: { id }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: async a => service.rollback(a.id as string) },
        { name: 'facet_plugin_remove', description: '移除一条登记（不删除插件目录本身，也不卸载已装载实例）。', inputSchema: { type: 'object', properties: { id }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false }, run: async a => { await service.remove(a.id as string); return { removed: a.id }; } },
        { name: 'facet_plugin_load', description: '装载一条已审批且已启用的登记为运行插件（读取目录下 facet-plugin.js 的 default 导出并挂载）。受信本地代码：与内置插件同进程同级信任，无 OS 沙箱；卸载用运行态控制。', inputSchema: { type: 'object', properties: { id }, required: ['id'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }, run: async a => loader.load(a.id as string) },
      ], ctx.signal);
    } }),
  };
}
