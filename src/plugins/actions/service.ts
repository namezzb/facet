import { setTimeout as sleep } from 'node:timers/promises';
import { FacetError } from '../../contracts/errors.js';
import type { Actions, ActionOutcome, ActionabilityEvidence } from '../../contracts/actions.js';
import type { Authority } from '../../contracts/authority.js';
import type { InputCommand, SdkInput } from '../../contracts/input.js';
import type { Observations, Observation, ObservedNode, Rect } from '../../contracts/observation.js';
import type { Query, Selector } from '../../contracts/query.js';
import type { ReadOptions } from '../../contracts/sdk.js';
import { claimAction } from './journal.js';
import { computeSwipeFromAnchor } from './swipe-geometry.js';

function scope(options: ReadOptions, lifetime: AbortSignal) {
  const timeout = options.timeoutMs ?? 30000;
  if (!Number.isInteger(timeout) || timeout < 1 || timeout > 120000) throw new FacetError('E_TIMEOUT', 'timeoutMs must be 1..120000');
  const signal = AbortSignal.any([lifetime, ...(options.signal ? [options.signal] : [])]);
  const deadline = performance.now() + timeout;
  const remaining = () => {
    signal.throwIfAborted(); const timeoutMs = Math.floor(deadline - performance.now());
    if (timeoutMs < 1) throw new FacetError('E_ACTION_TIMEOUT', 'Action deadline exceeded');
    return { timeoutMs, signal };
  };
  return { remaining, pause: async () => { const opts = remaining(); await sleep(Math.min(150, opts.timeoutMs), undefined, { signal }); } };
}
function fieldValue(node: ObservedNode): string | null {
  if (typeof node.attributes.value === 'string') return node.attributes.value;
  // Null is not an empty field. Secure fields may intentionally be unobservable.
  return node.text;
}
function holdsFocus(snapshot: Observation, node: ObservedNode): boolean {
  const byRef = new Map(snapshot.nodes.map(n => [n.ref, n]));
  const pending = [node];
  for (const n of pending) { if (n.state.focused === true) return true; for (const ref of n.children) { const child = byRef.get(ref); if (child) pending.push(child); } }
  return false;
}
function anchor(snapshot: Observation, node: ObservedNode): Rect {
  if (!node.frame || node.state.localHidden === true || node.state.enabled === false) throw new FacetError('E_ACTIONABILITY', 'Target has no usable frame or is hidden/disabled');
  let { x, y, width, height } = node.frame;
  let right = Math.min(x + width, snapshot.screen.width); let bottom = Math.min(y + height, snapshot.screen.height);
  x = Math.max(0, x); y = Math.max(0, y);
  const byRef = new Map(snapshot.nodes.map(n => [n.ref, n]));
  let parent = node.parent ? byRef.get(node.parent) : undefined;
  while (parent) {
    if (parent.state.localHidden === true) throw new FacetError('E_ACTIONABILITY', 'Ancestor is hidden');
    if ((parent.attributes.clipsToBounds === true || parent.attributes.clipChildren === true) && parent.frame) {
      x = Math.max(x, parent.frame.x); y = Math.max(y, parent.frame.y);
      right = Math.min(right, parent.frame.x + parent.frame.width); bottom = Math.min(bottom, parent.frame.y + parent.frame.height);
    }
    parent = parent.parent ? byRef.get(parent.parent) : undefined;
  }
  width = right - x; height = bottom - y;
  if (width <= 0 || height <= 0) throw new FacetError('E_ACTIONABILITY', 'Target is outside captured screen or clipped');
  return { x, y, width, height };
}

export function createActions(deps: { observe: Observations; query: Query; input: SdkInput; authority: Authority; directory: string; signal: AbortSignal }): Actions {
  const capture = (options: ReadOptions) => deps.observe.capture({ ...options, mode: 'full' });
  const resolve = (snapshot: Observation, selector: Selector) => deps.query.find(snapshot, selector, { strict: true }).nodes[0]!;
  return {
    async wait(selector, condition, options = {}) {
      if (!['present', 'absent', 'focused'].includes(condition)) throw new FacetError('E_WAIT_CONDITION', 'Unknown wait condition');
      const clock = scope(options, deps.signal);
      for (;;) {
        const snapshot = await capture(clock.remaining());
        if (options.sessionId && snapshot.sessionId !== options.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Wait belongs to another SDK session');
        const found = deps.query.find(snapshot, selector);
        if (condition === 'absent' ? found.total === 0 : condition === 'present' ? found.total > 0 : found.total === 1 && holdsFocus(snapshot, found.nodes[0]!)) return snapshot;
        await clock.pause();
      }
    },
    async perform(request, options = {}) {
      const clock = scope(options, deps.signal);
      if (!request.action || !['tap', 'doubleTap', 'longPress', 'swipe', 'fill', 'clear', 'key'].includes(request.action.kind)) throw new FacetError('E_ACTION', 'Unsupported action');
      if (request.action.kind === 'fill' && (typeof request.action.text !== 'string' || request.action.text.length > 10000)) throw new FacetError('E_ACTION', 'fill text exceeds budget');
      await deps.authority.guard(request.task, request.lease, async () => {});
      const journal = await claimAction(deps.directory, request);
      if (journal.existing) return journal.existing;
      const result: ActionOutcome = { requestId: request.requestId, state: 'not-dispatched', steps: [], actionability: [] };
      const evidence = (check: ActionabilityEvidence['check'], status: ActionabilityEvidence['status'], detail?: string, extra: Partial<ActionabilityEvidence> = {}) => {
        result.actionability.push({ check, status, ...(detail ? { detail } : {}), ...extra });
      };
      try {
        let snapshot = await capture(clock.remaining()); let node = resolve(snapshot, request.selector);
        result.beforeSnapshotId = snapshot.id;
        evidence('unique', 'passed', 'strict selector resolved exactly one node', { snapshotId: snapshot.id });
        const targetId = node.runtimeId;
        const check = () => {
          if (snapshot.sessionId !== request.sessionId) throw new FacetError('E_SESSION_CHANGED', 'Action belongs to another SDK session');
          if (!targetId || node.runtimeId !== targetId || !/^@(ios|android)-\d+$/.test(targetId)) throw new FacetError('E_TARGET_CHANGED', 'Native target identity changed or is unsupported');
        };
        const refresh = async () => { snapshot = await capture(clock.remaining()); node = resolve(snapshot, request.selector); check(); result.afterSnapshotId = snapshot.id; };
        check();
        const previous = anchor(snapshot, node); await clock.pause(); await refresh();
        const rect = anchor(snapshot, node);
        evidence('visible', 'passed', 'positive on-screen area remains after observed ancestor clipping', { snapshotId: snapshot.id });
        evidence('enabled', node.state.enabled === false ? 'failed' : node.state.enabled === true ? 'passed' : 'skipped', node.state.enabled === null ? 'provider did not report enabled; compatible mode' : undefined, { snapshotId: snapshot.id });
        if (node.state.enabled === false) throw new FacetError('E_ACTIONABILITY', 'Target is disabled');
        const occluded = node.attributes.occluded;
        evidence('receivesEvents', occluded === true ? 'failed' : occluded === false ? 'passed' : 'skipped', occluded === undefined ? 'occlusion/input dispatch fact unavailable; native expectedRuntimeId guard remains active' : occluded ? 'action point is observed occluded' : 'action point is observed unobstructed', { snapshotId: snapshot.id });
        if (occluded === true) throw new FacetError('E_ACTIONABILITY', 'Target action point is occluded');
        if ((['x', 'y', 'width', 'height'] as const).some(k => Math.abs(previous[k] - rect[k]) > 1)) {
          evidence('stable', 'failed', 'target moved by more than one logical unit across two captures', { captures: 2, snapshotId: snapshot.id });
          throw new FacetError('E_TARGET_MOVING', 'Target moved between observations');
        }
        evidence('stable', 'passed', 'same native target and frame across two captures', { captures: 2, snapshotId: snapshot.id });
        const send = async (command: InputCommand) => {
          check();
          const receipt = await deps.input.send({ task: request.task, lease: request.lease, sessionId: request.sessionId, expectedRuntimeId: targetId!, command }, clock.remaining());
          result.steps.push(receipt);
          if (receipt.state !== 'acknowledged') {
            evidence('dispatch', receipt.state === 'rejected' || receipt.state === 'not-dispatched' ? 'failed' : 'unsupported', receipt.error?.message ?? `input returned ${receipt.state}`);
            if (receipt.state === 'unknown') result.state = 'unknown';
            throw new FacetError(receipt.error?.code ?? 'E_INPUT_REJECTED', receipt.error?.message ?? `Input returned ${receipt.state}`);
          }
          result.state = 'partial';
          evidence('dispatch', 'passed', `${command.kind} acknowledged by ${receipt.backend ?? 'SDK'}`);
        };
        const action = request.action;
        if (action.kind === 'fill' || action.kind === 'clear') {
          evidence('editable', node.state.editable === true ? 'passed' : node.state.editable === false ? 'failed' : 'unsupported', node.state.editable === null ? 'provider did not confirm editable' : undefined, { snapshotId: snapshot.id });
          if (node.state.editable !== true) throw new FacetError('E_NOT_EDITABLE', 'Target is not confirmed editable');
          // Migrated text-entry sequence: caret at end -> observed focus -> backspaces -> empty confirmation -> insert.
          await send({ kind: 'tap', x: rect.width > 48 ? rect.x + rect.width - 12 : rect.x + rect.width / 2, y: rect.y + rect.height / 2 });
          do { await clock.pause(); await refresh(); } while (!holdsFocus(snapshot, node));
          evidence('focused', 'passed', 'fresh capture confirmed focus on target subtree', { snapshotId: snapshot.id });
          const value = fieldValue(node);
          if (value === null) throw new FacetError('E_VALUE_UNKNOWN', 'Cannot safely clear an unobservable value');
          const count = [...value].length;
          if (count > 500) throw new FacetError('E_TEXT_BUDGET', 'Clearing more than 500 codepoints requires a native adapter');
          for (let i = 0; i < count; i++) await send({ kind: 'key', key: 'backspace' });
          await clock.pause(); await refresh();
          if (fieldValue(node) !== '') throw new FacetError('E_CLEAR_UNCONFIRMED', 'Field did not confirm empty; no replacement text sent');
          evidence('cleared', 'passed', 'fresh capture confirmed empty value', { snapshotId: snapshot.id });
          const expected = action.kind === 'fill' ? action.text : '';
          if (expected) await send({ kind: 'text', text: expected });
          do { await clock.pause(); await refresh(); } while (fieldValue(node) !== expected);
          result.state = 'verified';
        } else if (action.kind === 'swipe') {
          if (!['up', 'down', 'left', 'right'].includes(action.direction)) throw new FacetError('E_SWIPE', 'Invalid direction');
          const swipe = computeSwipeFromAnchor({ x: rect.x, y: rect.y, w: rect.width, h: rect.height }, action.direction, action.distance, { w: snapshot.screen.width, h: snapshot.screen.height });
          await send({ kind: 'swipe', fromX: swipe.fromX, fromY: swipe.fromY, toX: swipe.toX, toY: swipe.toY, durationMs: action.durationMs ?? 350 });
          result.state = 'acknowledged';
        } else if (action.kind === 'key') {
          if (!holdsFocus(snapshot, node)) throw new FacetError('E_FOCUS', 'Key target is not focused');
          await send(action); result.state = 'acknowledged';
        } else {
          const point = { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 };
          await send(action.kind === 'longPress' ? { kind: 'longPress', ...point, durationMs: action.durationMs ?? 600 } : { kind: action.kind, ...point });
          result.state = 'acknowledged';
        }
      } catch (error) {
        const err = error as { code?: string; message?: string };
        result.error = { code: err.code ?? 'E_ACTION', message: err.message ?? String(error) };
      }
      // Preserve the actual outcome if bookkeeping fails after physical input. Pending marker prevents replay.
      try { await journal.finish!(result); }
      catch (error) { result.error = { code: 'E_ACTION_JOURNAL', message: `Outcome not persisted: ${String(error)}` }; }
      return result;
    },
  };
}
