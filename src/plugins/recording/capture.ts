import { setTimeout as delay } from 'node:timers/promises';
import { evidence } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import { observations } from '../../contracts/observation.js';
import { recordingCapture, type RecordedInteraction, type RecordingDocument } from '../../contracts/recording.js';
import { sdkEvents } from '../../contracts/streams.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const record = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === 'object' && !Array.isArray(v);
/** Passive capture only: installed SDK hooks decide which interactions are actually observable. */
export function recordingCapturePlugin(): PluginDefinition {
  return { id: 'builtin.recording-capture', title: '交互事件录制', description: '有界保存 SDK 已上报交互；不主动安装触摸 hook。', provides: [recordingCapture], requires: [sdkEvents, observations, evidence],
    load: async () => ({ activate(ctx) {
      const observe = ctx.use(observations); const events = ctx.use(sdkEvents); const store = ctx.use(evidence);
      const pending = new Set<Promise<unknown>>();
      ctx.effect('recording transactions', () => async () => { await Promise.allSettled([...pending]); });
      ctx.provide(recordingCapture, { capture(request, options = {}) {
        request = structuredClone(request);
        if (pending.size) throw new FacetError('E_RECORD_BUSY', 'One passive recording at a time');
        const limit = request.limit ?? 1000;
        const timeoutMs = options.timeoutMs ?? request.durationMs + 15000;
        if (!Number.isInteger(request.durationMs) || request.durationMs < 100 || request.durationMs > 60000 || !Number.isInteger(limit) || limit < 1 || limit > 2000
          || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000 || (request.title !== undefined && (typeof request.title !== 'string' || request.title.length > 256))
          || (request.captureSnapshots !== undefined && typeof request.captureSnapshots !== 'boolean') || (request.maxSnapshots !== undefined && (!Number.isInteger(request.maxSnapshots) || request.maxSnapshots < 1 || request.maxSnapshots > 20))) throw new FacetError('E_RECORD_ARGS', 'duration 100..60000 ms, limit 1..2000, timeout 1..120000 ms, title <=256, maxSnapshots 1..20');
        const work = (async () => {
          const connection = new AbortController(); const subscription = new AbortController();
          const signal = AbortSignal.any([ctx.signal, connection.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]);
          const snapshot = await observe.capture({ mode: 'minimal', signal });
          const document: RecordingDocument = { schema: 'facet.recording.v1', sessionId: snapshot.sessionId, startedAtMs: Date.now(), completedAtMs: 0, clock: 'host-receive', state: 'completed', steps: [], dropped: 0, invalid: 0, snapshotId: snapshot.id, snapshotCompletedAt: snapshot.completedAt, coverage: 'received-sdk-events-only' };
          let bytes = 0; let snapshotQueue = Promise.resolve(); let snapshots = 0; let snapshotFailures = 0;
          try {
            events.listen(message => {
              if (message.kind === 'closed') { connection.abort(new FacetError('E_SDK_CLOSED', message.reason)); return; }
              if (message.kind !== 'event') return;
              const data = message.data;
              if (!record(data) || typeof data.kind !== 'string' || !data.kind || !Number.isFinite(Date.parse(message.receivedAt))) { document.invalid++; return; }
              const size = Buffer.byteLength(JSON.stringify(data));
              if (size > 64 * 1024 || document.steps.length >= limit || bytes + size > 2 * 1024 * 1024) { document.dropped++; return; }
              if (data.point !== undefined && (!record(data.point) || !Number.isFinite(data.point.x) || !Number.isFinite(data.point.y))) { document.invalid++; return; }
              if (['text', 'key', 'direction'].some(key => data[key] !== undefined && typeof data[key] !== 'string')) { document.invalid++; return; }
              if (data.distance !== undefined && (typeof data.distance !== 'number' || !Number.isFinite(data.distance))) { document.invalid++; return; }
              const step: RecordedInteraction = { origin: 'sdk', receivedAtMs: Date.parse(message.receivedAt), interaction: data as RecordedInteraction['interaction'], ...(typeof data.timestamp === 'number' && Number.isFinite(data.timestamp) ? { sourceTsMs: data.timestamp } : {}) };
              if (record(data.hitView)) for (const key of ['accessibilityId', 'accessibilityLabel', 'text']) {
                const value = data.hitView[key];
                if (typeof value === 'string' && value.trim()) { step.selector = { [key]: value }; break; }
              }
              const storedBytes = Buffer.byteLength(JSON.stringify(step));
              if (bytes + storedBytes > 2 * 1024 * 1024) { document.dropped++; return; }
              document.steps.push(step); bytes += storedBytes;
              if (request.captureSnapshots && snapshots < (request.maxSnapshots ?? 20)) {
                snapshots++;
                snapshotQueue = snapshotQueue.then(async () => {
                  try {
                    const after = await observe.capture({ mode: 'minimal', signal });
                    if (after.sessionId !== document.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Step snapshot belongs to another SDK session');
                    const saved = await store.save(after, [], { title: `${request.title ?? '录制'} · step ${document.steps.indexOf(step) + 1}` }); step.afterEvidenceId = saved.id;
                  } catch { snapshotFailures++; }
                });
              }
            }, subscription.signal, { names: ['userInteraction'] });
            await delay(request.durationMs, undefined, { signal });
          } catch (error) { document.state = 'interrupted'; document.error = error instanceof Error ? error.message : String(error); }
          finally { subscription.abort(); await snapshotQueue; document.completedAtMs = Date.now(); }
          const summary = { sessionId: document.sessionId, state: document.state, steps: document.steps.length, dropped: document.dropped, invalid: document.invalid, snapshots, snapshotFailures, ...(document.error ? { error: document.error } : {}) };
          try {
            const saved = await store.save(snapshot, [{ name: 'recording.json', mimeType: 'application/json', bytes: Buffer.from(JSON.stringify(document)), capturedAt: new Date(document.completedAtMs).toISOString() }], { ...(request.title !== undefined ? { title: request.title } : {}) });
            return { ...summary, evidence: saved };
          } catch (error) { return { ...summary, evidence: null, archiveError: error instanceof Error ? error.message : String(error) }; }
        })();
        pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work;
      } });
    } }),
  };
}
