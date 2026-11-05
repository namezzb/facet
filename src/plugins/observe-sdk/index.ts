import { randomUUID } from 'node:crypto';
import { FacetError } from '../../contracts/errors.js';
import { observations, type Observation } from '../../contracts/observation.js';
import { decodeSdkIdentity, sdkConnection } from '../../contracts/sdk.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function observeSdkPlugin(options: { maxSnapshots?: number; maxNodes?: number; maxBytes?: number } = {}): PluginDefinition {
  const maxSnapshots = options.maxSnapshots ?? 20;
  const maxBytes = options.maxBytes ?? 32 * 1024 * 1024;
  if (!Number.isSafeInteger(maxSnapshots) || maxSnapshots <= 0) throw new FacetError('E_CONFIG', 'maxSnapshots must be positive');
  if (!Number.isSafeInteger(maxBytes) || maxBytes <= 0) throw new FacetError('E_CONFIG', 'maxBytes must be positive');
  return {
    id: 'builtin.observe-sdk', title: 'SDK 原生观测', description: '捕获不可变节点快照，保留来源、几何与未知事实。',
    provides: [observations], requires: [sdkConnection],
    load: async () => {
      const { normalizeSdk } = await import('./normalize.js');
      return { activate(ctx) {
        const sdk = ctx.use(sdkConnection);
        const cache = new Map<string, { snapshot: Observation; bytes: number }>();
        let bytes = 0;
        ctx.effect('bounded snapshot memory', () => () => { cache.clear(); bytes = 0; });
        ctx.provide(observations, {
          async capture(input = {}) {
            const mode = input.mode ?? 'full';
            if (!['full', 'minimal'].includes(mode)) throw new FacetError('E_CAPTURE_MODE', 'Expected full or minimal capture');
            const signal = input.signal ? AbortSignal.any([input.signal, ctx.signal]) : ctx.signal;
            const start = sdk.describe();
            const startedAt = new Date().toISOString();
            const budget = input.timeoutMs ?? 10000;
            if (!Number.isSafeInteger(budget) || budget <= 0) throw new FacetError('E_CONFIG', 'timeoutMs must be positive');
            const deadline = performance.now() + budget;
            const remaining = () => {
              const ms = Math.floor(deadline - performance.now());
              if (ms <= 0) throw new FacetError('E_SDK_TIMEOUT', 'Capture deadline exceeded');
              return { signal, timeoutMs: ms };
            };
            // Screen facts can change within a connection (for example, rotation).
            const fresh = decodeSdkIdentity(await sdk.read('getDeviceInfo', {}, remaining()));
            if (fresh.appBundleId !== start.identity.appBundleId || fresh.stableDeviceId !== start.identity.stableDeviceId) throw new FacetError('E_SESSION_CHANGED', 'SDK identity changed within its connection');
            const raw = await sdk.read('getHierarchySnapshot', { captureMode: mode }, remaining());
            if (signal.aborted) throw new FacetError('E_CANCELLED', 'Observation cancelled');
            if (!sdk.describe().connected || sdk.describe().sessionId !== start.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Connection changed during capture');
            const result = normalizeSdk(raw, { id: randomUUID(), sessionId: start.sessionId, identity: fresh, startedAt, completedAt: new Date().toISOString(), mode }, options.maxNodes);
            const size = Buffer.byteLength(JSON.stringify(result));
            if (size > maxBytes) throw new FacetError('E_CAPTURE_LIMIT', 'Snapshot exceeds memory byte budget');
            cache.set(result.id, { snapshot: result, bytes: size }); bytes += size;
            while (cache.size > maxSnapshots || bytes > maxBytes) {
              const first = cache.keys().next().value!;
              bytes -= cache.get(first)!.bytes; cache.delete(first);
            }
            return structuredClone(result);
          },
          get(id) {
            const result = cache.get(id);
            if (!result) throw new FacetError('E_SNAPSHOT_NOT_FOUND', 'Snapshot absent or evicted; persistent evidence must be loaded explicitly', { id });
            return structuredClone(result.snapshot);
          },
          list: () => [...cache.values()].map(({ snapshot: s }) => ({ id: s.id, sessionId: s.sessionId, completedAt: s.completedAt, nodes: s.nodes.length })),
        });
      } };
    },
  };
}
