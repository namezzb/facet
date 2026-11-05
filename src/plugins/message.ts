import type { PluginContext } from '../runtime/contracts.js';
import { clock, message } from './example-contracts.js';

export function activate(ctx: PluginContext): void {
  const source = ctx.use(clock);
  ctx.provide(message, { read: () => ({ text: '插件调用已连通', ...source.read() }) });
}
