import { deviceLogs, type LogPlatform, type LogCaptureRequest } from '../../contracts/logs.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function logToolsPlugin(platform: LogPlatform): PluginDefinition {
  return { id: `builtin.tools-logs-${platform}`, title: `${platform} 日志工具`, description: '同一有界日志契约供 CLI/MCP 使用。', provides: [], requires: [toolCatalog, deviceLogs[platform]],
    load: async () => ({ activate(ctx) {
      const logs = ctx.use(deviceLogs[platform]);
      ctx.use(toolCatalog).register([{
        name: `facet_${platform.replaceAll('-', '_')}_logs`, description: '按明确设备和 App 采集系统日志，最多 60 秒/2000 条/4 MiB。返回真实过滤方式、时间来源、readerConfirmed 和截断/退出信息；不启动 App、不清日志、不创建 tunnel。长采集需提高调用 timeout。',
        inputSchema: { type: 'object', properties: {
          target: { type: 'object', properties: { platform: { const: platform }, serial: { type: 'string', minLength: 1 } }, required: ['platform', 'serial'], additionalProperties: false },
          bundleId: { type: 'string', minLength: 1, maxLength: 255 }, durationMs: { type: 'integer', minimum: 100, maximum: 60000 },
          maxEntries: { type: 'integer', minimum: 1, maximum: 2000 }, maxBytes: { type: 'integer', minimum: 1, maximum: 4194304 },
          tunnelInfoPort: { type: 'integer', minimum: 1, maximum: 65535 },
          filter: { type: 'object', properties: { minLevel: { enum: ['debug', 'info', 'warn', 'error'] }, contains: { type: 'string', maxLength: 4096 }, tag: { type: 'string', maxLength: 4096 } }, additionalProperties: false },
        }, required: ['target', 'bundleId', 'durationMs'], additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (a, signal) => logs.capture(a as unknown as LogCaptureRequest, { signal }),
      }], ctx.signal);
    } }),
  };
}
