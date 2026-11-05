import { runtimeControl, type PluginDefinition } from './runtime/contracts.js';
import { clock, message } from './plugins/example-contracts.js';
import type { InspectorOptions } from './plugins/inspector.js';
import { sdkPlugin } from './plugins/sdk-ws/index.js';
import { observeIosPlugin } from './plugins/observe-ios/index.js';
import { queryPlugin } from './plugins/query/index.js';
import { evidencePlugin } from './plugins/evidence/index.js';
import { toolCatalogPlugin } from './plugins/tools/catalog.js';
import { offlineToolsPlugin, liveToolsPlugin } from './plugins/tools/domain.js';
import { cliPlugin } from './plugins/cli/index.js';

export function agentProfile(options: { directory: string; sdkUrl?: string; expectedApp?: string }): PluginDefinition[] {
  const plugins = [toolCatalogPlugin(), evidencePlugin({ directory: options.directory }), queryPlugin(), offlineToolsPlugin(), cliPlugin()];
  if (options.sdkUrl) plugins.push(sdkPlugin({ url: options.sdkUrl }), observeIosPlugin(), liveToolsPlugin(options));
  return plugins;
}

export function profile(name: string, options: InspectorOptions): PluginDefinition[] {
  if (name === 'empty') return [];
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
