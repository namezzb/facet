import { pluginHostResources } from '../../contracts/plugin-host.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
const id = { type: 'string', pattern: '^external\\.[a-z][a-z0-9-]{0,63}$' }; const key = { type: 'string', pattern: '^[A-Za-z0-9_.:-]{1,128}$' };
const tool = (name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = false, destructive = false, openWorld = false): ToolDefinition => ({ name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false }, annotations: { readOnlyHint: !write, destructiveHint: destructive, openWorldHint: openWorld }, run });
export function pluginHostToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-plugin-host', title: '插件宿主资源工具', description: '审批后的插件存储、密钥、网络和 UI 声明。', provides: [], requires: [toolCatalog, pluginHostResources], load: async () => ({ activate(ctx) { const host = ctx.use(pluginHostResources); ctx.use(toolCatalog).register([
    tool('facet_plugin_surfaces', '列出已审批启用插件声明的 Panel/overlay；宿主渲染，不执行页面脚本。', {}, [], () => host.surfaces()),
    tool('facet_plugin_storage_get', '读取插件私有 KV。调用方必须显式给 pluginId，权限由 manifest 校验。', { pluginId: id, key }, ['pluginId', 'key'], a => host.storageGet(a.pluginId as string, a.key as string)),
    tool('facet_plugin_storage_set', '写插件私有 KV；expected 可做 compare-and-set。', { pluginId: id, key, value: {}, expected: {} }, ['pluginId', 'key', 'value'], a => host.storageSet(a.pluginId as string, a.key as string, a.value, a.expected), true),
    tool('facet_plugin_storage_delete', '删除插件私有 KV。', { pluginId: id, key }, ['pluginId', 'key'], a => host.storageDelete(a.pluginId as string, a.key as string).then(() => ({ deleted: true })), true, true),
    tool('facet_plugin_secret_status', '只返回声明密钥是否存在与来源，不返回明文。', { pluginId: id, key }, ['pluginId', 'key'], a => host.secretStatus(a.pluginId as string, a.key as string)),
    tool('facet_plugin_secret_set', '写入插件声明的 macOS Keychain 密钥；挂载密钥只读。', { pluginId: id, key, value: { type: 'string', minLength: 1, maxLength: 65536 } }, ['pluginId', 'key', 'value'], a => host.secretSet(a.pluginId as string, a.key as string, a.value as string).then(() => ({ isSet: true })), true, true),
    tool('facet_plugin_secret_delete', '删除插件声明的 Keychain 密钥。', { pluginId: id, key }, ['pluginId', 'key'], a => host.secretDelete(a.pluginId as string, a.key as string).then(() => ({ deleted: true })), true, true),
    tool('facet_plugin_fetch', '经 manifest hosts 白名单发起 HTTPS 请求；拒绝字面私网/回环、凭据头、重定向和 >4 MiB 响应。', { pluginId: id, request: { type: 'object' } }, ['pluginId', 'request'], a => host.fetch(a.pluginId as string, a.request as Parameters<typeof host.fetch>[1]), true, false, true),
  ], ctx.signal); } }) };
}
