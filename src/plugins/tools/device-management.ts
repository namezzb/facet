import { deviceManagement, type DeviceOperationRequest, type DeviceTarget } from '../../contracts/device-management.js';
import type { ManagedPlatformKind } from '../../contracts/device-management.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const text = { type: 'string', minLength: 1, maxLength: 1024 };
const target = { type: 'object', properties: { platform: { enum: ['android', 'harmony', 'ios-simulator', 'ios-usb'] }, serial: text }, required: ['platform', 'serial'], additionalProperties: false };
const object = (properties: Record<string, unknown>, required: string[]) => ({ type: 'object' as const, properties, required, additionalProperties: false });
const operation = { oneOf: [
  object({ kind: { const: 'launch' }, bundleId: text, activity: text, abilityName: text, args: { type: 'array', items: { type: 'string', maxLength: 4096 }, maxItems: 64 } }, ['kind', 'bundleId']),
  object({ kind: { enum: ['stop', 'uninstall'] }, bundleId: text }, ['kind', 'bundleId']),
  object({ kind: { const: 'install' }, path: text, sha256: { type: 'string', pattern: '^[a-fA-F0-9]{64}$' } }, ['kind', 'path']),
  object({ kind: { enum: ['wake', 'sleep', 'reboot'] } }, ['kind']),
  object({ kind: { const: 'rotate' }, orientation: { enum: ['portrait', 'landscape'] } }, ['kind', 'orientation']),
  object({ kind: { const: 'setLocation' }, latitude: { type: 'number', minimum: -90, maximum: 90 }, longitude: { type: 'number', minimum: -180, maximum: 180 } }, ['kind', 'latitude', 'longitude']),
  object({ kind: { const: 'resetLocation' } }, ['kind']),
] };

export function deviceManagementToolsPlugin(platform: ManagedPlatformKind, enableControl = false): PluginDefinition {
  return {
    id: `builtin.tools-device-management-${platform}`, title: `${platform} App 管理工具`, description: '同一工具契约连接 CLI/MCP，写操作需要本机使用权。',
    provides: [], requires: [toolCatalog, deviceManagement[platform]],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(deviceManagement[platform]); const prefix = platform.replaceAll('-', '_');
      // ios-usb：target 工具由诊断插件以同名提供（同一 authorityTarget 语义）；App 列表能力不存在，不暴露。
      const base: ToolDefinition[] = platform === 'ios-usb' ? [] : [
        { name: `facet_${prefix}_target`, description: '取得平台 serial 对应的 authorityTarget；不能用 SDK 租约替代。USB/网络别名与 SDK ID 尚未自动归并。', inputSchema: object({ target }, ['target']), annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: a => service.target(a.target as DeviceTarget) },
        { name: `facet_${prefix}_apps`, description: '列出应用与可选版本；Harmony 基础列表含系统包，Simulator 系统项仅主屏名单。', inputSchema: object({ target, withVersion: { type: 'boolean' }, includeSystem: { type: 'boolean' } }, ['target']), annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: (a, signal) => service.apps(a.target as DeviceTarget, { signal, withVersion: a.withVersion === true, includeSystem: a.includeSystem === true }) },
      ];
      ctx.use(toolCatalog).register([
        ...base,
        ...(enableControl ? [
          { name: `facet_${prefix}_manage`, description: `执行一次安装/卸载/启动/停止${platform === 'ios-usb' ? '（go-ios 通道另支持定位模拟/重置，不支持电源/旋转/重启）' : '/唤醒/休眠/旋转/重启'}。需 task 与平台 target 的 lease；无自动重试或请求去重。acknowledged 仅表示命令返回，unknown 必须先核对设备状态${platform === 'android' ? '；重启发送后设备离线属预期' : ''}。`, inputSchema: object({ target, task: object({ id: text, token: text }, ['id', 'token']), lease: { type: 'object' }, operation }, ['target', 'task', 'lease', 'operation']), annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: true }, run: (a: Record<string, unknown>, signal: AbortSignal) => service.perform(a as unknown as DeviceOperationRequest, { signal }) },
          { name: `facet_${prefix}_exec`, description: `受控设备命令逃生舱：argv 直传平台工具（host 补设备寻址，不过宿主 shell）。长尾兜底，不是语义化原语的替代品。${platform === 'ios-usb' ? 'go-ios 无 shell 只读形态，一律要求 task 与 lease' : '只读形态（shell + 只读二进制，无 shell 元字符）免 task/lease；其余按写入要求 task 与 lease'}。非 0 退出是设备侧事实；resolvedArgv 为审计而回显。`, inputSchema: object({ target, argv: { type: 'array', items: { type: 'string', maxLength: 4096 }, minItems: 1, maxItems: 64 }, task: object({ id: text, token: text }, ['id', 'token']), lease: { type: 'object' }, timeoutMs: { type: 'integer', minimum: 1000, maximum: 120000 } }, ['target', 'argv']), annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: true }, run: (a: Record<string, unknown>, signal: AbortSignal) => service.exec(a as unknown as Parameters<typeof service.exec>[0], { signal }) },
        ] : []),
      ], ctx.signal);
    } }),
  };
}
