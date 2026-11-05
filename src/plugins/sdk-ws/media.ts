import { setTimeout as delay } from 'node:timers/promises';
import { authorityTarget, type Authority } from '../../contracts/authority.js';
import { FacetError } from '../../contracts/errors.js';
import { decodeSdkIdentity } from '../../contracts/sdk.js';
import type { SdkMedia, MediaRunResult, MediaOptions } from '../../contracts/streams.js';
import type { SdkSocket } from './client.js';

const record = (value: unknown): value is Record<string, unknown> => value !== null && typeof value === 'object' && !Array.isArray(value);
function validate(configuration: MediaOptions): void {
  if (!configuration || !['jpeg', 'h264'].includes(configuration.codec)) throw new FacetError('E_MEDIA_CONFIG', 'Expected jpeg or h264 codec');
  const ranges = { fps: [1, 60], quality: [1, 100], maxSize: [0, 7680], bitrate: [250000, 20000000], keyframeInterval: [1, 300] } as const;
  for (const [key, value] of Object.entries(configuration)) {
    if (key === 'codec') continue;
    const range = ranges[key as keyof typeof ranges];
    if (!range || !Number.isInteger(value) || value < range[0] || value > range[1]) throw new FacetError('E_MEDIA_CONFIG', `Invalid ${key}`);
  }
}

export function createMedia(socket: SdkSocket, authority: Authority, lifetime: AbortSignal): { service: SdkMedia; drain(): Promise<void> } {
  let busy = false; const pending = new Set<Promise<unknown>>();
  // Pending calls also terminate when the SDK socket/lifetime closes. No reconnect or replay.
  const service: SdkMedia = { capture(input, listener, options = {}) {
    const request = structuredClone(input);
    if (busy) throw new FacetError('E_MEDIA_BUSY', 'One media transaction per SDK connection');
    busy = true;
    const run = (async (): Promise<MediaRunResult> => {
      const startedAt = new Date().toISOString(); let result: MediaRunResult | undefined;
      let needsStop = false; let stopAcknowledged = false; let nativeSessionId: string | undefined; let codec: string | undefined; let backend: string | undefined;
      const warnings: string[] = [];
      const subscriptions = new AbortController(); const disconnected = new AbortController();
      const finish = (state: MediaRunResult['state'], error?: MediaRunResult['error']): MediaRunResult => ({ state, sessionId: request.sessionId, startedAt, completedAt: new Date().toISOString(), stopAcknowledged, warnings,
        ...(nativeSessionId ? { nativeSessionId } : {}), ...(codec ? { codec } : {}), ...(backend ? { backend } : {}), ...(error ? { error } : {}) });
      try {
        validate(request.configuration);
        if (!Number.isInteger(request.durationMs) || request.durationMs < 100 || request.durationMs > 60000) throw new FacetError('E_MEDIA_DURATION', 'durationMs must be 100..60000');
        const timeoutMs = options.timeoutMs ?? Math.min(120000, request.durationMs + 15000);
        if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_MEDIA_TIMEOUT', 'timeoutMs must be 1..120000');
        const signal = AbortSignal.any([lifetime, disconnected.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]);
        signal.throwIfAborted();
        await authority.guard(request.task, request.lease, async current => {
          const state = socket.describe();
          if (!state.connected || state.sessionId !== request.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Media belongs to an old SDK session');
          const identity = decodeSdkIdentity(await socket.read('getDeviceInfo', {}, { signal }));
          if (identity.appBundleId !== state.identity.appBundleId || authorityTarget(identity) !== current.deviceId) throw new FacetError('E_TARGET_MISMATCH', 'Media lease does not match SDK identity');
          const remaining = current.expiresAt - Date.now();
          if (remaining < request.durationMs + 5000) throw new FacetError('E_MEDIA_LEASE', 'Lease must cover capture plus five seconds for cleanup');
          const activeSignal = AbortSignal.any([signal, AbortSignal.timeout(Math.ceil(remaining))]);
          socket.listen(message => {
            if (message.kind === 'closed') { disconnected.abort(new FacetError('E_SDK_CLOSED', message.reason)); return; }
            if (!nativeSessionId) return;
            if (message.kind === 'event' && (!record(message.data) || message.data.sessionId !== nativeSessionId)) return;
            listener(message);
          }, subscriptions.signal, { binary: true, names: ['liveViewFrame', 'liveViewState'] });
          try {
            let response: unknown;
            try {
              response = await socket.media('startLiveView', { ...request.configuration, captureMode: 'app-render' }, { signal: activeSignal });
              needsStop = true;
            } catch (error) {
              if ((error as { code?: string }).code === 'E_SDK_DELIVERY_UNKNOWN') needsStop = true;
              throw error;
            }
            if (!record(response) || response.ok !== true || typeof response.sessionId !== 'string' || !['jpeg', 'h264'].includes(String(response.codec))) throw new FacetError('E_MEDIA_START', 'SDK did not acknowledge a supported media session');
            nativeSessionId = response.sessionId; codec = response.codec as string;
            backend = typeof response.streamBackend === 'string' ? response.streamBackend : undefined;
            if (codec !== request.configuration.codec) warnings.push(`SDK selected ${codec} instead of ${request.configuration.codec}`);
            if (codec === 'h264') await socket.media('requestKeyframe', { sessionId: nativeSessionId }, { signal: activeSignal });
            await delay(request.durationMs, undefined, { signal: activeSignal });
          } finally {
            subscriptions.abort();
            if (needsStop) {
              try {
                // Cleanup stays inside arbitration, even when the caller cancelled its wait.
                const stopped = await socket.media('stopLiveView', { ...(nativeSessionId ? { sessionId: nativeSessionId } : {}) }, { timeoutMs: 3000 });
                stopAcknowledged = record(stopped) && stopped.ok === true;
              } catch (error) { warnings.push(`Media cleanup unknown: ${String(error)}`); }
            }
          }
          result = finish(stopAcknowledged ? 'completed' : 'unknown');
        });
        return result!;
      } catch (error) {
        const e = error as { code?: string; name?: string; message?: string };
        if (result) { result.warnings.push(`Authority bookkeeping: ${e.message ?? String(error)}`); return result; }
        return finish(needsStop ? 'unknown' : 'not-dispatched', { code: e.code ?? (e.name === 'AbortError' ? 'E_CANCELLED' : 'E_MEDIA'), message: e.message ?? String(error) });
      } finally { subscriptions.abort(); busy = false; }
    })();
    pending.add(run); void run.then(() => pending.delete(run), () => pending.delete(run));
    return run;
  } };
  return { service, drain: async () => { await Promise.allSettled([...pending]); } };
}
