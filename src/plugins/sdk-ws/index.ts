import { sdkConnection } from '../../contracts/sdk.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import type { SdkOptions } from './client.js';

export function sdkPlugin(options: SdkOptions): PluginDefinition {
  return {
    id: 'builtin.sdk-ws', title: 'SDK 直连', description: '读取真实 App SDK；管理连接、请求期限与清理。',
    provides: [sdkConnection], requires: [],
    load: async () => {
      const { SdkSocket } = await import('./client.js');
      return { async activate(ctx) {
        const socket = new SdkSocket(options);
        ctx.effect('SDK WebSocket', () => () => socket.close());
        await socket.connect(ctx.signal);
        ctx.provide(sdkConnection, {
          describe: () => socket.describe(),
          read: (method, params, readOptions) => socket.read(method, params, readOptions),
        });
      } };
    },
  };
}
