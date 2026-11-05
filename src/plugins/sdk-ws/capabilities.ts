import { authorityTarget, type Authority } from '../../contracts/authority.js';
import type { NativeCapabilities } from '../../contracts/capabilities.js';
import { FacetError } from '../../contracts/errors.js';
import { decodeSdkIdentity } from '../../contracts/sdk.js';
import type { InputReceipt } from '../../contracts/input.js';
import type { SdkSocket } from './client.js';
const record = (x: unknown): x is Record<string, unknown> => x !== null && typeof x === 'object' && !Array.isArray(x);

export function createCapabilities(socket: SdkSocket, authority: Authority, lifetime: AbortSignal): NativeCapabilities {
  return {
    list: options => socket.read('devicePluginListCapabilities', {}, { ...options, signal: AbortSignal.any([lifetime, ...(options?.signal ? [options.signal] : [])]) }),
    async invoke(request, options = {}) {
      const startedAt = new Date().toISOString(); let receipt: InputReceipt | undefined;
      const finish = (state: InputReceipt['state'], extra: Partial<InputReceipt> = {}): InputReceipt => ({ state, sessionId: request.sessionId, startedAt, completedAt: new Date().toISOString(), ...extra });
      try {
        const timeoutMs = options.timeoutMs ?? 10000;
        if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_TIMEOUT', 'timeoutMs must be 1..120000');
        const deadline = performance.now() + timeoutMs;
        const signal = AbortSignal.any([lifetime, ...(options.signal ? [options.signal] : [])]);
        const remaining = () => { signal.throwIfAborted(); const ms = Math.floor(deadline - performance.now()); if (ms <= 0) throw new FacetError('E_TIMEOUT', 'Capability deadline exceeded'); return { signal, timeoutMs: ms }; };
        if (![request.requestId, request.capabilityId, request.method].every(x => typeof x === 'string' && x.length > 0 && x.length <= 256) || !record(request.payload)) throw new FacetError('E_CAPABILITY_INPUT', 'Expected requestId, capabilityId, method and payload object');
        await authority.guard(request.task, request.lease, async current => {
          const state = socket.describe();
          if (!state.connected || state.sessionId !== request.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Native call belongs to another SDK session');
          const identity = decodeSdkIdentity(await socket.read('getDeviceInfo', {}, remaining()));
          if (authorityTarget(identity) !== current.deviceId || identity.appBundleId !== state.identity.appBundleId) throw new FacetError('E_TARGET_MISMATCH', 'Native call lease does not match SDK identity');
          const list = await socket.read('devicePluginListCapabilities', {}, remaining());
          const cap = record(list) && Array.isArray(list.capabilities) ? list.capabilities.find(v => record(v) && v.capabilityId === request.capabilityId) : undefined;
          if (!record(cap) || cap.state !== 'ready' || !Array.isArray(cap.methods) || !cap.methods.includes(request.method)) throw new FacetError('E_CAPABILITY_UNAVAILABLE', 'SDK does not advertise this ready capability/method');
          const readOptions = remaining();
          if (Date.now() >= current.expiresAt) throw new FacetError('E_FENCE_STALE', 'Lease expired before native dispatch');
          const response = await socket.invokeCapability({ requestId: request.requestId, capabilityId: request.capabilityId, method: request.method, payload: request.payload, timeoutMs: readOptions.timeoutMs }, readOptions);
          if (!record(response)) throw new FacetError('E_SDK_DELIVERY_UNKNOWN', 'Malformed native capability receipt');
          // Extensions may fail after partial work; keep the response without claiming zero effects.
          receipt = finish(response.error !== undefined ? 'unknown' : 'acknowledged', { response });
        });
        return receipt!;
      } catch (error) {
        const err = error as { code?: string; message?: string };
        if (receipt) return { ...receipt, warnings: [`Authority bookkeeping failed: ${String(error)}`] };
        return finish(err.code === 'E_SDK_DELIVERY_UNKNOWN' ? 'unknown' : 'not-dispatched', { error: { code: err.code ?? 'E_CAPABILITY', message: err.message ?? String(error) } });
      }
    },
  };
}
