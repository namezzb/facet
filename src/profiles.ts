import { runtimeControl, type PluginDefinition } from './runtime/contracts.js';
import { clock, message } from './plugins/example-contracts.js';
import type { InspectorOptions } from './plugins/inspector.js';
import { sdkPlugin } from './plugins/sdk-ws/index.js';
import { observeSdkPlugin } from './plugins/observe-sdk/index.js';
import { queryPlugin } from './plugins/query/index.js';
import { evidencePlugin } from './plugins/evidence/index.js';
import { toolCatalogPlugin } from './plugins/tools/catalog.js';
import { offlineToolsPlugin, liveToolsPlugin } from './plugins/tools/domain.js';
import { cliPlugin } from './plugins/cli/index.js';
import { toolCatalog } from './contracts/tools.js';
import { authorityPlugin } from './plugins/authority/index.js';
import { authorityToolsPlugin } from './plugins/tools/authority.js';
import { inputToolsPlugin } from './plugins/tools/input.js';
import { actionsPlugin } from './plugins/actions/index.js';
import { actionToolsPlugin } from './plugins/tools/actions.js';
import { inspectionPlugin } from './plugins/inspection/index.js';
import { designTokensPlugin } from './plugins/design-tokens/index.js';
import { tokenCatalogFilePlugin } from './plugins/design-tokens/catalog-file.js';
import { inspectionToolsPlugin, tokenToolsPlugin } from './plugins/tools/inspection.js';
import { catalogTokenToolsPlugin } from './plugins/tools/token-catalog.js';
import { sdkToolsPlugin } from './plugins/tools/sdk.js';
import { platformPlugin } from './plugins/platform/index.js';
import { platformToolsPlugin } from './plugins/tools/platform.js';
import { deviceManagementPlugin } from './plugins/device-management/index.js';
import { iosUsbDeviceManagementPlugin } from './plugins/device-management/ios-usb.js';
import { deviceManagementToolsPlugin } from './plugins/tools/device-management.js';
import { eventsPlugin } from './plugins/events/index.js';
import { mediaPlugin } from './plugins/media/index.js';
import { videoPackagePlugin } from './plugins/media/package.js';
import { eventsToolsPlugin, mediaToolsPlugin } from './plugins/tools/streams.js';
import { recordingAnalysisPlugin } from './plugins/recording/analysis.js';
import { recordingCapturePlugin } from './plugins/recording/capture.js';
import { replayPlugin } from './plugins/replay/index.js';
import { recordingAnalysisToolsPlugin, recordingCaptureToolsPlugin, replayToolsPlugin } from './plugins/tools/recording.js';
import { logsPlugin } from './plugins/logs/index.js';
import { logToolsPlugin } from './plugins/tools/logs.js';
import { iosDiagnosticsPlugin } from './plugins/diagnostics/ios.js';
import { iosDiagnosticToolsPlugin } from './plugins/tools/diagnostics.js';
import { filesPlugin } from './plugins/files/index.js';
import { debugToolsPlugin } from './plugins/tools/debug.js';
import { fileToolsPlugin } from './plugins/tools/files.js';
import { reviewsPlugin } from './plugins/reviews/index.js';
import { reviewToolsPlugin } from './plugins/tools/reviews.js';
import { reviewAnchorToolsPlugin } from './plugins/reviews/anchor.js';
import { reviews } from './contracts/reviews.js';
import { pluginRegistryPlugin } from './plugins/registry/index.js';
import { externalPluginsPlugin } from './plugins/registry/loader.js';
import { pluginRegistryToolsPlugin } from './plugins/tools/registry.js';
import { upgradeCheckToolsPlugin } from './plugins/upgrade/index.js';
import { dependenciesToolsPlugin } from './plugins/dependencies/index.js';
import { canvasPlugin } from './plugins/canvas/index.js';
import { canvasToolsPlugin } from './plugins/tools/canvas.js';
import { workspacePlugin } from './plugins/workspace/index.js';
import { agentPlugin } from './plugins/agent/index.js';
import { agentToolsPlugin, workspaceToolsPlugin } from './plugins/tools/agent.js';
import { pluginHostResourcesPlugin } from './plugins/registry/host-resources.js';
import { pluginHostToolsPlugin } from './plugins/tools/plugin-host.js';
import { operationsPlugin } from './plugins/operations/index.js';
import { operationsToolsPlugin } from './plugins/tools/operations.js';
import { packageSourcesPlugin } from './plugins/packages/index.js';
import { packageSourceToolsPlugin } from './plugins/tools/packages.js';
import { logArchivePlugin } from './plugins/logs/archive.js';
import { logArchiveToolsPlugin } from './plugins/tools/log-archive.js';
import { mediaSessionsPlugin } from './plugins/media/sessions.js';
import { mediaSessionToolsPlugin } from './plugins/tools/media-sessions.js';
import { homedir } from 'node:os';
import { resolve } from 'node:path';

export function agentProfile(options: { directory: string; sdkUrl?: string; expectedApp?: string; control?: boolean; authorityDirectory?: string; platformTools?: boolean; designCatalog?: string; pluginDirectory?: string; workspaceRoot?: string; agentsConfig?: string }): PluginDefinition[] {
  const pluginDirectory = options.pluginDirectory ?? resolve(homedir(), '.facet/plugins');
  const plugins = [toolCatalogPlugin(), evidencePlugin({ directory: options.directory }), queryPlugin(), offlineToolsPlugin(), cliPlugin(), inspectionPlugin(), inspectionToolsPlugin(), designTokensPlugin(), tokenToolsPlugin(), videoPackagePlugin(), recordingAnalysisPlugin(), recordingAnalysisToolsPlugin(), reviewsPlugin(resolve(options.directory, 'reviews')), reviewToolsPlugin(), reviewAnchorToolsPlugin(), canvasPlugin(options.directory), canvasToolsPlugin(), pluginRegistryPlugin(pluginDirectory), pluginRegistryToolsPlugin(), externalPluginsPlugin(), pluginHostResourcesPlugin(pluginDirectory), pluginHostToolsPlugin(), upgradeCheckToolsPlugin(), dependenciesToolsPlugin(), operationsPlugin(options.directory), operationsToolsPlugin(), packageSourcesPlugin(options.directory), packageSourceToolsPlugin()];
  if (options.workspaceRoot) plugins.push(workspacePlugin(options.workspaceRoot), workspaceToolsPlugin(), agentPlugin({ directory: options.directory, configPath: options.agentsConfig ?? resolve(homedir(), '.facet/agents.json') }), agentToolsPlugin());
  if (options.designCatalog) plugins.push(tokenCatalogFilePlugin(options.designCatalog), catalogTokenToolsPlugin());
  if (options.platformTools) for (const platform of ['android', 'harmony', 'ios-simulator'] as const) {
    plugins.push(platformPlugin(platform), platformToolsPlugin(platform), deviceManagementPlugin(platform, options.control), deviceManagementToolsPlugin(platform, options.control));
  }
  if (options.platformTools) {
    plugins.push(platformPlugin('ios-usb'), platformToolsPlugin('ios-usb'), iosUsbDeviceManagementPlugin(options.control), deviceManagementToolsPlugin('ios-usb', options.control), iosDiagnosticsPlugin(options.control), iosDiagnosticToolsPlugin(options.control));
    for (const platform of ['android', 'harmony', 'ios-usb'] as const) plugins.push(logsPlugin(platform), logToolsPlugin(platform), logArchivePlugin(platform, options.directory), logArchiveToolsPlugin(platform), filesPlugin(platform, options.control), fileToolsPlugin(platform, options.control));
  }
  if (options.sdkUrl || options.control) plugins.push(authorityPlugin({ directory: options.authorityDirectory ?? resolve(homedir(), '.facet/control') }), authorityToolsPlugin());
  if (options.sdkUrl) plugins.push(sdkPlugin({ url: options.sdkUrl, enableInput: true, enableCapabilities: true, enableMedia: true, enableDebug: true, ...(options.expectedApp ? { expectedApp: options.expectedApp } : {}) }), observeSdkPlugin(), liveToolsPlugin(options), inputToolsPlugin(), actionsPlugin(resolve(options.directory, 'actions')), actionToolsPlugin(), sdkToolsPlugin(), debugToolsPlugin(), eventsPlugin(), eventsToolsPlugin(), mediaPlugin(), mediaToolsPlugin(), mediaSessionsPlugin(), mediaSessionToolsPlugin(), recordingCapturePlugin(), recordingCaptureToolsPlugin(), replayPlugin(resolve(options.directory, 'replays')), replayToolsPlugin());
  return plugins;
}

export function profile(name: string, options: InspectorOptions & { sdkUrl?: string; directory?: string; expectedApp?: string; authorityDirectory?: string; designCatalog?: string; workspaceRoot?: string; agentsConfig?: string; control?: boolean; platformTools?: boolean; pluginDirectory?: string }): PluginDefinition[] {
  if (name === 'empty') return [];
  if (name === 'device-inspector' || name === 'device-host') {
    if (!options.directory) throw new Error('device-inspector requires an evidence directory');
    return [
      ...agentProfile({ ...options, directory: options.directory }).map(plugin => plugin.id === 'builtin.tools' ? { ...plugin, pinned: true } : plugin),
      {
        id: 'builtin.inspector', title: name === 'device-host' ? '远程设备主机' : '设备检查器', description: '真实树、截图和离线证据；复用 CLI/MCP 工具契约。',
        provides: [], requires: [runtimeControl, toolCatalog], pinned: true,
        load: async () => {
          const { createInspector } = await import('./plugins/inspector.js');
          return { activate: ctx => createInspector({ ...options, page: 'device', tools: ctx.use(toolCatalog) }).activate(ctx) };
        },
      },
    ];
  }
  if (name === 'offline-review') {
    if (!options.directory) throw new Error('offline-review requires an evidence directory');
    return [
      ...agentProfile({ ...options, directory: options.directory }),
      {
        id: 'builtin.inspector', title: '走查页面', description: '离线走查界面：证据回读、标注、评论与人工复核受信入口。',
        provides: [], requires: [runtimeControl, toolCatalog, reviews], pinned: true,
        load: async () => {
          const { createInspector } = await import('./plugins/inspector.js');
          return { activate: ctx => createInspector({ ...options, page: 'review', tools: ctx.use(toolCatalog), reviewsService: ctx.use(reviews) }).activate(ctx) };
        },
      },
    ];
  }
  if (name === 'workbench') {
    if (!options.directory) throw new Error('workbench requires a data directory');
    return [
      ...agentProfile({ ...options, directory: options.directory }),
      {
        id: 'builtin.inspector', title: 'Facet 工作台', description: '画布、工作区、Agent、设备墙、插件和运维的按需界面。',
        provides: [], requires: [runtimeControl, toolCatalog], pinned: true,
        load: async () => {
          const { createInspector } = await import('./plugins/inspector.js');
          return { activate: ctx => createInspector({ ...options, page: 'workbench', tools: ctx.use(toolCatalog) }).activate(ctx) };
        },
      },
    ];
  }
  if (name !== 'inspector') throw new Error(`Unknown profile: ${name}`);
  return [
    {
      id: 'example.clock', title: '时钟提供者', description: '每秒计数；停用时回收定时器。',
      provides: [clock], requires: [], load: () => import('./plugins/clock.js'),
    },
    {
      id: 'example.message', title: '示例消费者', description: '依赖时钟服务；依赖消失时自动暂停。',
      provides: [message], requires: [clock], load: () => import('./plugins/message.js'),
    },
    {
      id: 'builtin.inspector', title: '运行态检查器', description: '当前页面与本地 API；本身也是插件。',
      provides: [], requires: [runtimeControl], pinned: true,
      load: async () => (await import('./plugins/inspector.js')).createInspector(options),
    },
  ];
}
