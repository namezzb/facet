import { createHash } from 'node:crypto';
import { actions } from '../../contracts/actions.js';
import { authority } from '../../contracts/authority.js';
import { evidence } from '../../contracts/evidence.js';
import { FacetError } from '../../contracts/errors.js';
import { observations } from '../../contracts/observation.js';
import { query } from '../../contracts/query.js';
import { replay, type ReplayResult } from '../../contracts/replay.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { replayScriptSchema } from './schema.js';

/** Sequential fail-fast loop adapted from ReplayEngine, bound to contracts rather than loopback HTTP. */
export function replayPlugin(directory: string): PluginDefinition {
  return { id: 'builtin.replay', title: '受控回放', description: '顺序动作/等待/断言/证据；失败停止，持久去重。', provides: [replay], requires: [actions, authority, observations, query, evidence],
    load: async () => {
      const { Ajv } = await import('ajv'); const { claimExecution } = await import('../../adapters/execution/receipt.js');
      const ajv = new Ajv({ strict: false }); const validate = ajv.compile(replayScriptSchema);
      return { activate(ctx) {
        const action = ctx.use(actions); const gate = ctx.use(authority); const observe = ctx.use(observations); const select = ctx.use(query); const store = ctx.use(evidence);
        const pending = new Set<Promise<unknown>>();
        ctx.effect('replay transactions', () => async () => { await Promise.allSettled([...pending]); });
        ctx.provide(replay, { run(input, options = {}) {
          const request = structuredClone(input);
          if (pending.size) throw new FacetError('E_REPLAY_BUSY', 'One replay per plugin instance');
          if (!validate(request.script) || Buffer.byteLength(JSON.stringify(request.script)) > 1024 * 1024) throw new FacetError('E_REPLAY_SCRIPT', ajv.errorsText(validate.errors));
          const timeoutMs = options.timeoutMs ?? 30000;
          if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_REPLAY_TIMEOUT', 'timeoutMs must be 1..120000');
          const signal = AbortSignal.any([ctx.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]);
          const deadline = performance.now() + timeoutMs;
          const remaining = () => { signal.throwIfAborted(); return { signal, timeoutMs: Math.max(1, Math.ceil(deadline - performance.now())) }; };
          const capture = async () => {
            const snapshot = await observe.capture({ ...remaining(), mode: 'full' });
            if (snapshot.sessionId !== request.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Replay belongs to another SDK session');
            return snapshot;
          };
          const work = (async (): Promise<ReplayResult> => {
            await gate.guard(request.task, request.lease, async () => { signal.throwIfAborted(); });
            const result: ReplayResult = { requestId: request.requestId, state: 'unknown', startedAt: new Date().toISOString(), completedAt: '', steps: [], error: 'Already started or interrupted; do not automatically replay' };
            const { task, ...body } = request;
            const receipt = await claimExecution(directory, request.requestId, { ...body, taskId: task.id }, result);
            if (receipt.existing) return receipt.existing;
            let next = 0;
            try {
              // Validate every selector before any action. Matching remains fresh at each step.
              const baseline = await capture();
              for (const step of request.script.steps) if ('selector' in step) select.find(baseline, step.selector, { limit: 1 });
              result.state = 'completed'; delete result.error;
              for (; next < request.script.steps.length; next++) {
                const step = request.script.steps[next]!; const start = performance.now();
                const row: ReplayResult['steps'][number] = { index: next, kind: step.kind, state: 'failed', durationMs: 0 };
                result.steps.push(row);
                try {
                  signal.throwIfAborted();
                  if (step.kind === 'action') {
                    // Stable child IDs prevent a changed process lifetime from replaying a finished physical action.
                    const childId = createHash('sha256').update(`replay:${request.requestId}:${next}`).digest('hex');
                    row.outcome = await action.perform({ requestId: childId, task, lease: request.lease, sessionId: request.sessionId, selector: step.selector, action: step.action }, remaining());
                    if (row.outcome.state === 'acknowledged' || row.outcome.state === 'verified') row.state = row.outcome.state;
                    else { row.state = row.outcome.state === 'unknown' ? 'unknown' : 'failed'; row.error = row.outcome.error?.message ?? row.outcome.state; }
                  } else if (step.kind === 'wait') {
                    const snapshot = await action.wait(step.selector, step.condition, { ...remaining(), sessionId: request.sessionId });
                    row.snapshotId = snapshot.id; row.state = 'passed';
                  } else {
                    const snapshot = await capture(); row.snapshotId = snapshot.id;
                    if (step.kind === 'snapshot') {
                      row.evidenceId = (await store.save(snapshot, [], { ...(step.title !== undefined ? { title: step.title } : {}) })).id; row.state = 'passed';
                    } else {
                      row.count = select.find(snapshot, step.selector, { limit: 1 }).total;
                      row.state = row.count === step.count ? 'passed' : 'failed';
                      if (row.state === 'failed') row.error = `Expected ${step.count} matches, got ${row.count}`;
                    }
                  }
                } catch (error) {
                  row.state = step.kind === 'action' ? 'unknown' : 'failed'; row.error = error instanceof Error ? error.message : String(error);
                } finally { row.durationMs = Math.round(performance.now() - start); }
                if (row.state === 'failed' || row.state === 'unknown') { result.state = row.state === 'unknown' ? 'unknown' : 'stopped'; next++; break; }
              }
            } catch (error) { result.state = 'stopped'; result.error = error instanceof Error ? error.message : String(error); }
            for (; next < request.script.steps.length; next++) result.steps.push({ index: next, kind: request.script.steps[next]!.kind, state: 'skipped', durationMs: 0 });
            result.completedAt = new Date().toISOString();
            try { await receipt.finish!(result); }
            catch (error) { result.error = `Outcome persistence failed: ${String(error)}`; }
            return result;
          })();
          pending.add(work); void work.then(() => pending.delete(work), () => pending.delete(work)); return work;
        } });
      } };
    },
  };
}
