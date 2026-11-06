import { createHash } from 'node:crypto';
import { authorityTarget, type Authority } from '../../contracts/authority.js';
import type { DebugControl, DebugOperation } from '../../contracts/debug.js';
import { FacetError } from '../../contracts/errors.js';
import type { InputReceipt } from '../../contracts/input.js';
import { decodeSdkIdentity, type ReadOptions } from '../../contracts/sdk.js';
import type { SdkSocket } from './client.js';

const record = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v);
const allowed = ['getDebugLeases', 'setDebugLease', 'releaseDebugLease', 'handleDebugWatcher', 'setDesignMode', 'getWindowSecureBypass', 'setWindowSecureBypass', 'setTouchVisualizer', 'setConsoleCapture', 'readConsoleLogs'];
function methods(value: unknown): string[] {
  if (!record(value) || !Array.isArray(value.plugins)) throw new FacetError('E_DEBUG_PROTOCOL', 'SDK plugin catalog is malformed');
  const declared = value.plugins.flatMap(row => record(row) && row.enabled === true && Array.isArray(row.methods) ? row.methods : []);
  return allowed.filter(method => declared.includes(method));
}
function validate(op: DebugOperation): void {
  if (!record(op) || !['configure', 'release', 'handleWatcher', 'designMode', 'windowSecureBypass', 'touchVisualizer', 'consoleCapture'].includes(op.kind)) throw new FacetError('E_DEBUG_INPUT', 'Unknown debug operation');
  if ((op.kind === 'configure' || op.kind === 'release') && !['watcher', 'popupShield'].includes(op.feature)) throw new FacetError('E_DEBUG_INPUT', 'Unknown debug feature');
  if (op.kind === 'configure' || op.kind === 'designMode' || op.kind === 'windowSecureBypass' || op.kind === 'touchVisualizer' || op.kind === 'consoleCapture') {
    if (!Number.isInteger(op.ttlMs) || op.ttlMs < 1 || op.ttlMs > 60000) throw new FacetError('E_DEBUG_INPUT', 'ttlMs must be 1..60000');
  }
  if (op.kind === 'designMode' && typeof op.enabled !== 'boolean') throw new FacetError('E_DEBUG_INPUT', 'enabled must be boolean');
  if ((op.kind === 'windowSecureBypass' || op.kind === 'consoleCapture') && typeof op.enabled !== 'boolean') throw new FacetError('E_DEBUG_INPUT', 'enabled must be boolean');
  if (op.kind === 'touchVisualizer' && (!record(op.config) || typeof op.config.enabled !== 'boolean' || Buffer.byteLength(JSON.stringify(op.config)) > 65536)) throw new FacetError('E_DEBUG_INPUT', 'touchVisualizer requires config <=64 KiB with enabled boolean');
  if (op.kind === 'configure') {
    if (!record(op.config) || Buffer.byteLength(JSON.stringify(op.config)) > 65536 || typeof op.config.enabled !== 'boolean') throw new FacetError('E_DEBUG_INPUT', 'Expected config <= 64 KiB with enabled boolean');
    if (op.feature === 'popupShield' && Object.keys(op.config).length !== 1) throw new FacetError('E_DEBUG_INPUT', 'popupShield accepts only enabled');
    if (op.feature === 'watcher' && (!Array.isArray(op.config.rules) || op.config.rules.length > 100 || op.config.rules.some(rule => !record(rule)) || (op.config.gateOnCommand !== undefined && typeof op.config.gateOnCommand !== 'boolean'))) throw new FacetError('E_DEBUG_INPUT', 'watcher requires rules array <= 100 and optional gateOnCommand boolean');
  }
}

export function createDebug(socket: SdkSocket, authority: Authority, lifetime: AbortSignal): DebugControl {
  const expiry = new Map<string, ReturnType<typeof setTimeout>>();
  lifetime.addEventListener('abort', () => { for (const timer of expiry.values()) clearTimeout(timer); expiry.clear(); }, { once: true });
  const readOptions = (options: ReadOptions = {}) => ({ ...options, signal: AbortSignal.any([lifetime, ...(options.signal ? [options.signal] : [])]) });
  return {
    async status(options = {}) {
      const opts = readOptions(options);
      const supported = methods(await socket.read('getBuiltinPlugins', {}, opts));
      return { sessionId: socket.describe().sessionId, methods: supported,
        leases: supported.includes('getDebugLeases') ? await socket.read('getDebugLeases', {}, opts) : null,
        warnings: ['Temporary overrides are App-process local; this is not physical-device or cross-host fencing.', 'Android popup shield and Harmony debug leases are not implemented. Design mode also requires a live control connection.'] };
    },
    async control(request, options = {}) {
      const startedAt = new Date().toISOString(); let receipt: InputReceipt | undefined;
      const finish = (state: InputReceipt['state'], extra: Partial<InputReceipt> = {}): InputReceipt => ({ state, sessionId: request.sessionId, startedAt, completedAt: new Date().toISOString(), ...extra });
      try {
        validate(request.operation);
        const timeout = options.timeoutMs ?? 10000;
        if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_TIMEOUT', 'timeoutMs must be 1..120000');
        const deadline = performance.now() + timeout;
        const signal = readOptions(options).signal;
        const remaining = () => { signal.throwIfAborted(); const ms = Math.floor(deadline - performance.now()); if (ms < 1) throw new FacetError('E_TIMEOUT', 'Debug call deadline exceeded'); return { signal, timeoutMs: ms }; };
        await authority.guard(request.task, request.lease, async current => {
          const state = socket.describe();
          if (!state.connected || state.sessionId !== request.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Debug call belongs to another SDK session');
          const identity = decodeSdkIdentity(await socket.read('getDeviceInfo', {}, remaining()));
          if (authorityTarget(identity) !== current.deviceId || identity.appBundleId !== state.identity.appBundleId) throw new FacetError('E_TARGET_MISMATCH', 'Debug lease does not match SDK identity');
          const supported = methods(await socket.read('getBuiltinPlugins', {}, remaining()));
          const op = request.operation;
          const method = op.kind === 'configure' ? 'setDebugLease' : op.kind === 'release' ? 'releaseDebugLease' : op.kind === 'handleWatcher' ? 'handleDebugWatcher' : op.kind === 'designMode' ? 'setDesignMode' : op.kind === 'windowSecureBypass' ? 'setWindowSecureBypass' : op.kind === 'touchVisualizer' ? 'setTouchVisualizer' : 'setConsoleCapture';
          if (!supported.includes(method)) throw new FacetError('E_DEBUG_UNAVAILABLE', `SDK does not advertise ${method}`);
          if (op.kind === 'configure' || op.kind === 'release') {
            const status = await socket.read('getDebugLeases', {}, remaining());
            if (!record(status) || status.schema !== 'facet.debug-leases.v1' || !Array.isArray(status.leases) || !status.leases.some(row => record(row) && row.feature === op.feature)) throw new FacetError('E_DEBUG_UNAVAILABLE', `SDK does not implement ${op.feature}`);
          }
          const dispatch = remaining();
          if (current.expiresAt <= Date.now()) throw new FacetError('E_FENCE_STALE', 'Authority lease expired before dispatch');
          // Never send task credentials. Same task + fence can explicitly release across CLI connections.
          const holder = createHash('sha256').update(JSON.stringify([request.task.id, request.task.token, current.leaseId, current.fenceEpoch])).digest('hex');
          let params: Record<string, unknown> = { holder };
          if (op.kind === 'configure' || op.kind === 'designMode') {
            const ttlMs = Math.min(op.ttlMs, Math.floor(current.expiresAt - Date.now() - dispatch.timeoutMs - 250));
            if (ttlMs < 1) throw new FacetError('E_FENCE_STALE', 'Renew authority lease to leave time for RPC and native expiry');
            params = op.kind === 'configure' ? { holder, feature: op.feature, config: op.config, ttlMs } : { holder, on: op.enabled, ttlMs };
          } else if (op.kind === 'release') params.feature = op.feature;
          else if (op.kind === 'windowSecureBypass' || op.kind === 'consoleCapture') params = { enabled: op.enabled };
          else if (op.kind === 'touchVisualizer') params = structuredClone(op.config);
          const response = await socket.debug(method, params, dispatch);
          if (!record(response)) throw new FacetError('E_SDK_DELIVERY_UNKNOWN', 'Malformed debug receipt');
          if (op.kind === 'windowSecureBypass' || op.kind === 'touchVisualizer' || op.kind === 'consoleCapture') {
            const previous = expiry.get(op.kind); if (previous) clearTimeout(previous);
            const revertMethod = method; const revertParams = op.kind === 'touchVisualizer' ? { enabled: false, mode: 'off' } : { enabled: false };
            const timer = setTimeout(() => { expiry.delete(op.kind); void socket.debug(revertMethod, revertParams, { timeoutMs: 3000 }).catch(() => {}); }, op.ttlMs); timer.unref(); expiry.set(op.kind, timer);
          }
          receipt = finish('acknowledged', { response, warnings: ['Native acknowledgement is not device validation; past watcher taps cannot be undone.', 'Temporary controls use native leases or a best-effort host reset at TTL. A host/SDK disconnect can prevent reset; task close is not immediate remote revocation. No automatic renew or retry.'] });
        });
        return receipt!;
      } catch (error) {
        if (receipt) return { ...receipt, warnings: [...(receipt.warnings ?? []), `Authority bookkeeping failed: ${String(error)}`] };
        const err = error as { code?: string; message?: string };
        return finish(err.code === 'E_SDK_DELIVERY_UNKNOWN' ? 'unknown' : 'not-dispatched', { error: { code: err.code ?? 'E_DEBUG', message: err.message ?? String(error) } });
      }
    },
  };
}
