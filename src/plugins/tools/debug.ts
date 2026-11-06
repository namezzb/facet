import { debugControl, type DebugRequest } from '../../contracts/debug.js';
import { sdkConnection } from '../../contracts/sdk.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function debugToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-debug', title: '临时调试控制', description: '端侧到期的 watcher/弹窗保护与设计模式。', provides: [], requires: [toolCatalog, sdkConnection, debugControl],
    load: async () => ({ activate(ctx) {
      const debug = ctx.use(debugControl); const sdk = ctx.use(sdkConnection);
      ctx.use(toolCatalog).register([
        { name: 'facet_debug_status', description: '读取 SDK 实际支持的调试方法、临时配置和剩余 TTL，不开启调试。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (_, signal) => debug.status({ signal }) },
        { name: 'facet_debug_control', description: '配置/释放临时 watcher 或 iOS popupShield、主动处理 App 弹窗、开启设计模式。须带 task/lease。watcher 会点击 App 元素，也可能在后续查询前自动点击。TTL 最多 60 秒，端侧自动回退基线，不持久化或自动续租；CLI 退出不会立即撤销，设计模式例外需要活连接。',
          inputSchema: { type: 'object', properties: { task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, operation: { oneOf: [
            { type: 'object', properties: { kind: { const: 'configure' }, feature: { enum: ['watcher', 'popupShield'] }, config: { type: 'object' }, ttlMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'feature', 'config', 'ttlMs'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'release' }, feature: { enum: ['watcher', 'popupShield'] } }, required: ['kind', 'feature'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'handleWatcher' } }, required: ['kind'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'designMode' }, enabled: { type: 'boolean' }, ttlMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'enabled', 'ttlMs'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'windowSecureBypass' }, enabled: { type: 'boolean' }, ttlMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'enabled', 'ttlMs'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'touchVisualizer' }, config: { type: 'object' }, ttlMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'config', 'ttlMs'], additionalProperties: false },
            { type: 'object', properties: { kind: { const: 'consoleCapture' }, enabled: { type: 'boolean' }, ttlMs: { type: 'integer', minimum: 1, maximum: 60000 } }, required: ['kind', 'enabled', 'ttlMs'], additionalProperties: false },
          ] } }, required: ['task', 'lease', 'operation'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: true },
          run: (args, signal) => debug.control({ ...args, sessionId: args.sessionId ?? sdk.describe().sessionId } as unknown as DebugRequest, { signal }) },
      ], ctx.signal);
    } }),
  };
}
