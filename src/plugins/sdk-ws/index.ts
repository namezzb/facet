import { debugControl } from '../../contracts/debug.js';
import { sdkConnection } from '../../contracts/sdk.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import type { SdkOptions } from './client.js';
import { authority } from '../../contracts/authority.js';
import { sdkInput } from '../../contracts/input.js';
import { nativeCapabilities } from '../../contracts/capabilities.js';
import { sdkEvents, sdkMedia } from '../../contracts/streams.js';

export function sdkPlugin(options: SdkOptions): PluginDefinition {
  return {
    id: 'builtin.sdk-ws', title: 'SDK 直连', description: '读取真实 App SDK；管理连接、请求期限与清理。',
    provides: [sdkConnection, sdkEvents, ...(options.enableInput ? [sdkInput] : []), ...(options.enableCapabilities ? [nativeCapabilities] : []), ...(options.enableMedia ? [sdkMedia] : []), ...(options.enableDebug ? [debugControl] : [])], requires: options.enableInput || options.enableCapabilities || options.enableMedia || options.enableDebug ? [authority] : [],
    load: async () => {
      const { SdkSocket } = await import('./client.js');
      return { async activate(ctx) {
        const socket = new SdkSocket(options);
        let mediaCleanup: (() => Promise<void>) | undefined;
        ctx.effect('SDK WebSocket and streams', () => async () => { await mediaCleanup?.(); await socket.close(); });
        await socket.connect(ctx.signal);
        ctx.provide(sdkConnection, {
          describe: () => socket.describe(),
          read: (method, params, readOptions) => socket.read(method, params, readOptions),
        });
        ctx.provide(sdkEvents, { listen: (listener, signal, filter) => socket.listen(listener, signal, filter) });
        if (options.enableMedia) {
          const { createMedia } = await import('./media.js');
          const controller = createMedia(socket, ctx.use(authority), ctx.signal);
          mediaCleanup = () => controller.drain();
          ctx.provide(sdkMedia, controller.service);
        }
        if (options.enableDebug) {
          const { createDebug } = await import('./debug.js');
          ctx.provide(debugControl, createDebug(socket, ctx.use(authority), ctx.signal));
        }
        if (options.enableInput) {
          const { controlledInput } = await import('./input.js');
          ctx.provide(sdkInput, controlledInput(socket, ctx.use(authority), ctx.signal));
        }
        if (options.enableCapabilities) {
          const { createCapabilities } = await import('./capabilities.js');
          ctx.provide(nativeCapabilities, createCapabilities(socket, ctx.use(authority), ctx.signal));
        }
      } };
    },
  };
}
