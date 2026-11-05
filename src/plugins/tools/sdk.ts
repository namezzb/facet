import { nativeCapabilities, type CapabilityCall } from '../../contracts/capabilities.js';
import { sdkConnection, sdkReadMethods, type SdkReadMethod } from '../../contracts/sdk.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function sdkToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-sdk', title: 'SDK 诊断与原生扩展', description: '原始事实/事件/日志和原生 capability bridge，不解释业务。', provides: [], requires: [toolCatalog, sdkConnection, nativeCapabilities],
    load: async () => ({ activate(ctx) {
      const sdk = ctx.use(sdkConnection); const capabilities = ctx.use(nativeCapabilities);
      ctx.use(toolCatalog).register([
        { name: 'facet_sdk_read', description: '读取 SDK 原始事实、窗口、事件、console、watcher/popup 状态；缺能力保留 SDK 错误。不会自动开启日志捕获。', inputSchema: { type: 'object', properties: { method: { enum: [...sdkReadMethods] }, params: { type: 'object' } }, required: ['method'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (a, signal) => sdk.read(a.method as SdkReadMethod, (a.params ?? {}) as Record<string, unknown>, { signal }) },
        { name: 'facet_capabilities', description: '列出原生插件实际注册的能力、版本、方法和 readiness。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (_, signal) => capabilities.list({ signal }) },
        { name: 'facet_capability_invoke', description: '调用原生插件已声明且 ready 的方法。须带 task/lease，统一按写入仲裁。requestId 用于原生取消/关联，不承诺持久去重；unknown 不自动重试。', inputSchema: { type: 'object', properties: { task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, requestId: { type: 'string', minLength: 1, maxLength: 256 }, capabilityId: { type: 'string', minLength: 1 }, method: { type: 'string', minLength: 1 }, payload: { type: 'object' } }, required: ['task', 'lease', 'requestId', 'capabilityId', 'method', 'payload'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: true }, run: (a, signal) => capabilities.invoke({ ...a, sessionId: a.sessionId ?? sdk.describe().sessionId } as unknown as CapabilityCall, { signal }) },
      ], ctx.signal);
    } }),
  };
}
