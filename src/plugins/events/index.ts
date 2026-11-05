import { recentEvents, sdkEvents, type RecentEvents } from '../../contracts/streams.js';
import { sdkConnection } from '../../contracts/sdk.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function eventsPlugin(): PluginDefinition {
  return {
    id: 'builtin.events', title: 'SDK 事件与诊断缓冲', description: '订阅原生事件，保留来源和缺口；不自动打开 console 或媒体。', provides: [recentEvents], requires: [sdkEvents, sdkConnection],
    load: async () => ({ activate(ctx) {
      const sessionId = ctx.use(sdkConnection).describe().sessionId;
      const rows: Array<{ bytes: number; event: ReturnType<RecentEvents['recent']>['events'][number] }> = [];
      let cursor = 0; let bytes = 0; let dropped = 0;
      ctx.use(sdkEvents).listen(message => {
        if (message.kind !== 'event') return;
        const sequence = ++cursor; const size = Buffer.byteLength(JSON.stringify(message));
        if (size > 256 * 1024) { dropped++; return; }
        rows.push({ bytes: size, event: { sequence, receivedAt: message.receivedAt, name: message.name, data: message.data } }); bytes += size;
        while (rows.length > 512 || bytes > 2 * 1024 * 1024) { bytes -= rows.shift()!.bytes; dropped++; }
      }, ctx.signal, { excludeNames: ['liveViewFrame'] });
      ctx.provide(recentEvents, { recent(options = {}) {
        const after = options.after ?? 0; const limit = options.limit ?? 100;
        if (!Number.isSafeInteger(after) || after < 0 || !Number.isInteger(limit) || limit < 1 || limit > 512
          || (options.names !== undefined && (!Array.isArray(options.names) || options.names.length > 64 || options.names.some(name => typeof name !== 'string')))) throw new FacetError('E_EVENTS_QUERY', 'Invalid event cursor/filter/limit');
        const events = rows.filter(row => row.event.sequence > after && (!options.names || options.names.includes(row.event.name))).slice(0, limit).map(row => structuredClone(row.event));
        // A page cursor never skips unread matching events.
        return { sessionId, cursor: events.at(-1)?.sequence ?? cursor, dropped, events };
      } });
    } }),
  };
}
