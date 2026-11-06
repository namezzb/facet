import { platformDiscovery, type PlatformKind } from '../../contracts/platform.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function platformToolsPlugin(platform: PlatformKind): PluginDefinition {
  return {
    id: `builtin.tools-${platform}`, title: `${platform} 平台工具`, description: 'CLI/MCP 共用设备清单与诊断。',
    provides: [], requires: [toolCatalog, platformDiscovery[platform]],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(platformDiscovery[platform]);
      const prefix = platform.replaceAll('-', '_');
      ctx.use(toolCatalog).register([
        { name: `facet_${prefix}_devices`, description: `按次查询${platform === 'ios-simulator' ? '已启动 iOS 模拟器' : platform === 'ios-usb' ? 'go-ios 可见真机，配对/通道状态保持 unknown' : '平台可见设备'}；不代表 SDK 就绪、设备空闲或已获使用权。ADB/HDC 客户端可能启动其本机 daemon。`, inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (_, signal) => service.inventory({ signal }) },
        { name: `facet_${prefix}_doctor`, description: '检查工具路径和执行状态，不安装依赖、不重启工具服务；模拟器运行时状态由 devices 查询核实。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (_, signal) => service.doctor({ signal }) },
        { name: `facet_${prefix}_readiness`, description: '对明确 serial 做一次通道/配对探针；SDK endpoint 仍保持 unknown，由 SDK 连接插件单独证明。不会创建转发或隧道。', inputSchema: { type: 'object', properties: { serial: { type: 'string', minLength: 1, maxLength: 512 } }, required: ['serial'], additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (input, signal) => service.readiness(input.serial as string, { signal }) },
      ], ctx.signal);
    } }),
  };
}
