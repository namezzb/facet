import { FacetError } from '../../contracts/errors.js';
import { query } from '../../contracts/query.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function queryPlugin(): PluginDefinition {
  return {
    id: 'builtin.query', title: '节点查询', description: '对在线或离线快照执行选择器、严格定位和详情读取。',
    provides: [query], requires: [],
    load: async () => {
      const { evaluate, indexObservation } = await import('./evaluator.js');
      return { activate(ctx) {
        ctx.provide(query, {
          find(snapshot, selector, options = {}) {
            const limit = options.limit ?? 200;
            if (!Number.isSafeInteger(limit) || limit < 1 || limit > 50000) throw new FacetError('E_SELECTOR_BAD_ARGS', 'limit must be 1..50000');
            const result = evaluate(snapshot, selector);
            if (options.strict && result.length !== 1) throw new FacetError(result.length ? 'E_SELECTOR_AMBIGUOUS' : 'E_SELECTOR_NOT_FOUND', 'Expected exactly one matching node', { count: result.length });
            return { total: result.length, nodes: structuredClone(result.slice(0, limit)) };
          },
          detail(snapshot, ref) {
            const nodes = indexObservation(snapshot);
            if (!ref.startsWith(`${snapshot.id}/`)) throw new FacetError('E_REF_SNAPSHOT', 'Reference belongs to another snapshot');
            const node = nodes.get(ref);
            if (!node) throw new FacetError('E_REF_NOT_FOUND', 'Node does not exist in this snapshot');
            return structuredClone(node);
          },
          atPoint(snapshot, x, y) {
            indexObservation(snapshot);
            if (!Number.isFinite(x) || !Number.isFinite(y)) throw new FacetError('E_POINT', 'Expected finite screen-logical coordinates');
            const candidates = snapshot.nodes.filter(({ frame: f }) => f && f.width > 0 && f.height > 0 && x >= f.x && y >= f.y && x < f.x + f.width && y < f.y + f.height);
            return { basis: 'geometry-only' as const, candidates: structuredClone(candidates) };
          },
        });
      } };
    },
  };
}
