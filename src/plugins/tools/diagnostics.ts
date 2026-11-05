import { iosDiagnostics, type IosDiagnosticOptions, type IosDiagnostics } from '../../contracts/diagnostics.js';
import type { DeviceTarget } from '../../contracts/device-management.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const target = { type: 'object', properties: { platform: { const: 'ios-usb' }, serial: { type: 'string', minLength: 1 } }, required: ['platform', 'serial'], additionalProperties: false };
const tunnelInfoPort = { type: 'integer', minimum: 1, maximum: 65535 };
const read = { readOnlyHint: true, destructiveHint: false, openWorldHint: false };
export function iosDiagnosticToolsPlugin(enableControl = false): PluginDefinition {
  return { id: 'builtin.tools-diagnostics-ios-usb', title: 'iOS 真机诊断工具', description: '进程与崩溃报告诊断。', provides: [], requires: [toolCatalog, iosDiagnostics],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(iosDiagnostics);
      const options = (a: Record<string, unknown>, signal: AbortSignal): IosDiagnosticOptions => ({ signal, ...(typeof a.tunnelInfoPort === 'number' ? { tunnelInfoPort: a.tunnelInfoPort } : {}) });
      const definitions: ToolDefinition[] = (['processes', 'crashes'] as const).map(kind => ({
        name: `facet_ios_usb_${kind}`, description: `读取 iOS 真机 ${kind === 'processes' ? '进程' : '崩溃报告'}列表；原生 JSON 未识别时返回 rows:null 和原始输出，不能当作空列表。不会创建 tunnel、配对或启动 App。`,
        inputSchema: { type: 'object', properties: { target, tunnelInfoPort }, required: ['target'], additionalProperties: false }, annotations: read,
        run: (a, signal) => service[kind](a.target as DeviceTarget, options(a, signal)),
      }));
      definitions.unshift({
        name: 'facet_ios_usb_target', description: '返回该 iOS 真机 transport serial 的 authorityTarget，供 claim 使用；尚不与 SDK/App 自报 ID 或其他传输别名归并。',
        inputSchema: { type: 'object', properties: { target }, required: ['target'], additionalProperties: false }, annotations: read, run: a => service.target(a.target as DeviceTarget),
      });
      if (enableControl) definitions.push({
        name: 'facet_ios_usb_crash_read', description: '读取一个真机崩溃报告，返回 base64/SHA-256，最多 8 MiB 响应。需 task/lease 对应该平台 serial；暂存仅在本次调用存活，不修改设备报告。',
        inputSchema: { type: 'object', properties: { target, tunnelInfoPort, name: { type: 'string', minLength: 1, maxLength: 256 }, task: { type: 'object' }, lease: { type: 'object' } }, required: ['target', 'name', 'task', 'lease'], additionalProperties: false }, annotations: read,
        async run(a, signal) { const { bytes, ...metadata } = await service.readCrash(a as unknown as Parameters<IosDiagnostics['readCrash']>[0], options(a, signal)); return { ...metadata, bytes: bytes.byteLength, encoding: 'base64', data: Buffer.from(bytes).toString('base64') }; },
      });
      ctx.use(toolCatalog).register(definitions, ctx.signal);
    } }),
  };
}
