import type { PluginContext } from '../runtime/contracts.js';
import { clock } from './example-contracts.js';

export function activate(ctx: PluginContext): void {
  let ticks = 0;
  ctx.effect('clock interval', () => {
    const timer = setInterval(() => ticks++, 1000);
    return () => clearInterval(timer);
  });
  ctx.provide(clock, { read: () => ({ ticks, at: new Date().toISOString() }) });
}
