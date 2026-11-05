import { authorityTarget, type Authority } from '../../contracts/authority.js';
import { FacetError } from '../../contracts/errors.js';
import { decodeSdkIdentity } from '../../contracts/sdk.js';
import type { InputCommand, InputReceipt, SdkInput } from '../../contracts/input.js';
import type { SdkSocket } from './client.js';

function validate(command: InputCommand, width: number, height: number): void {
  const point = (x: number, y: number) => {
    if (![x, y].every(Number.isFinite) || x < 0 || x >= width || y < 0 || y >= height) throw new FacetError('E_INPUT_COORDINATES', 'Expected in-screen logical coordinates');
  };
  const duration = (ms: number) => { if (!Number.isInteger(ms) || ms < 1 || ms > 5000) throw new FacetError('E_INPUT_DURATION', 'durationMs must be 1..5000'); };
  switch (command.kind) {
    case 'tap': case 'doubleTap': point(command.x, command.y); break;
    case 'longPress': point(command.x, command.y); duration(command.durationMs); break;
    case 'swipe': point(command.fromX, command.fromY); point(command.toX, command.toY); duration(command.durationMs); break;
    case 'text': if (typeof command.text !== 'string' || command.text.length > 10000) throw new FacetError('E_INPUT_TEXT', 'Text exceeds input budget'); break;
    case 'key': if (!['backspace', 'enter'].includes(command.key)) throw new FacetError('E_INPUT_KEY', 'iOS supports backspace or enter'); break;
    case 'dismissKeyboard': break;
    default: throw new FacetError('E_INPUT_KIND', 'Unsupported input kind');
  }
}
export function controlledInput(socket: SdkSocket, authority: Authority, lifetime: AbortSignal): SdkInput {
  return { async send(request, options = {}) {
    const startedAt = new Date().toISOString();
    let receipt: InputReceipt | undefined;
    const finish = (state: InputReceipt['state'], fields: Partial<InputReceipt> = {}): InputReceipt => ({ state, sessionId: request.sessionId, startedAt, completedAt: new Date().toISOString(), ...fields });
    try {
      const signal = AbortSignal.any([lifetime, ...(options.signal ? [options.signal] : [])]);
      const timeoutMs = options.timeoutMs ?? 10000;
      if (!Number.isInteger(timeoutMs) || timeoutMs <= 0 || timeoutMs > 120000) throw new FacetError('E_INPUT_TIMEOUT', 'timeoutMs must be 1..120000');
      const deadline = performance.now() + timeoutMs;
      const remaining = () => { signal.throwIfAborted(); const ms = Math.floor(deadline - performance.now()); if (ms <= 0) throw new FacetError('E_INPUT_TIMEOUT', 'Deadline expired before dispatch'); return { signal, timeoutMs: ms }; };
      await authority.guard(request.task, request.lease, async current => {
        remaining();
        const state = socket.describe();
        if (request.sessionId !== state.sessionId || !state.connected) throw new FacetError('E_SESSION_CHANGED', 'Input belongs to an old SDK session');
        const identity = decodeSdkIdentity(await socket.read('getDeviceInfo', {}, remaining()));
        if (!['ios', 'android'].includes(identity.deviceType)) throw new FacetError('E_PLATFORM', 'Native SDK input supports iOS/Android; Harmony requires a device-plane plugin');
        if (identity.appBundleId !== state.identity.appBundleId || authorityTarget(identity) !== current.deviceId) throw new FacetError('E_INPUT_TARGET', 'Lease or SDK identity does not match this device');
        validate(request.command, identity.screenWidth, identity.screenHeight);
        if (request.command.kind !== 'dismissKeyboard' && !new RegExp(`^@${identity.deviceType}-\\d+$`).test(request.expectedRuntimeId ?? '')) throw new FacetError('E_INPUT_GUARD', 'A native runtimeId is required; virtual-node guards need a framework adapter');
        if (request.command.kind === 'dismissKeyboard' && request.expectedRuntimeId !== undefined) throw new FacetError('E_INPUT_GUARD', 'dismissKeyboard has no single target');
        if (Date.now() >= current.expiresAt) throw new FacetError('E_FENCE_STALE', 'Lease expired before actual input dispatch');
        const raw = await socket.input({ command: request.command, ...(request.expectedRuntimeId ? { expectedRuntimeId: request.expectedRuntimeId } : {}), source: 'agent' }, remaining());
        if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new FacetError('E_SDK_DELIVERY_UNKNOWN', 'Malformed input receipt');
        const response = raw as Record<string, unknown>;
        const guarded = request.command.kind === 'dismissKeyboard' || response.guardPassed === true;
        const stateOfReply = response.guardPassed === false ? 'rejected' : response.success === true && guarded ? 'acknowledged' : 'unknown';
        receipt = finish(stateOfReply, { response, ...(typeof response.backend === 'string' ? { backend: response.backend } : {}) });
      });
      return receipt!;
    } catch (error) {
      const err = error as { code?: string; message?: string; name?: string };
      // A ledger flush error after a known SDK acknowledgement cannot change the physical outcome.
      if (receipt) return { ...receipt, warnings: [`Authority bookkeeping failed: ${err.message ?? String(error)}`] };
      return finish(err.code === 'E_SDK_DELIVERY_UNKNOWN' ? 'unknown' : 'not-dispatched', { error: { code: err.code ?? (err.name === 'AbortError' ? 'E_CANCELLED' : 'E_INPUT'), message: err.message ?? String(error) } });
    }
  } };
}
