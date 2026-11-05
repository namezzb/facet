import { afterEach, describe, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { query, type Selector } from '../src/contracts/query.js';
import { normalizeSdk } from '../src/plugins/observe-sdk/normalize.js';
import { evaluate, indexObservation } from '../src/plugins/query/evaluator.js';
import { queryPlugin } from '../src/plugins/query/index.js';

function snapshot() {
  const frame = (y: number) => ({ x: 10, y, width: 80, height: 30 });
  return normalizeSdk({ displayItems: [{ cls: 'Window', oid: 1, frame: { x: 0, y: 0, width: 400, height: 800 }, subitems: [
    { cls: 'Button', oid: 2, accessibilityIdentifier: 'save', text: 'Save', click: true, enabled: true, frame: frame(300), subitems: [] },
    { cls: 'Panel', oid: 3, frame: frame(100), subitems: [
      { cls: 'Button', oid: 4, text: 'Save', accessibilityLabel: 'save', click: true, enabled: false, frame: frame(100), subitems: [] },
      { cls: 'Label', oid: 5, text: 'HELLO', frame: frame(50), subitems: [] },
    ] },
  ] }] }, { id: 'snapshot', sessionId: 'epoch', mode: 'full', startedAt: '', completedAt: '', identity: { deviceType: 'ios', stableDeviceId: 'dev', appBundleId: 'app', screenWidth: 400, screenHeight: 800, screenScale: 3 } });
}
const match = (by: 'text' | 'type' | 'testId', value: string): Selector => ({ op: 'match', by, value });
const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0)) await host.stop(); });

describe('snapshot query', () => {
  it('supports boolean composition, parent references, subtree predicates and unknown state', () => {
    const s = snapshot();
    const buttons = match('text', 'Save');
    expect(evaluate(s, buttons)).toHaveLength(2);
    expect(evaluate(s, { op: 'and', items: [buttons, match('testId', 'save')] })).toHaveLength(1);
    expect(evaluate(s, { op: 'or', items: [buttons, buttons] })).toHaveLength(2);
    s.nodes.forEach(n => { n.stablePath = '/deliberately/unrelated'; });
    expect(evaluate(s, { op: 'descendant', parent: match('type', 'Panel'), child: buttons }).map(n => n.runtimeId)).toEqual(['@ios-4']);
    expect(evaluate(s, { op: 'filter', base: match('type', 'Panel'), has: buttons, hasText: { kind: 'string', value: 'hello', exact: true, ignoreCase: true } })).toHaveLength(1);
    expect(evaluate(s, { op: 'filter', base: { op: 'all' }, state: { enabled: false } }).map(n => n.runtimeId)).toEqual(['@ios-4']);
    expect(evaluate(s, { op: 'filter', base: buttons, hasNotText: 'HELLO', hasNot: match('type', 'Label') })).toHaveLength(2);
    expect(() => evaluate(s, { op: 'filter', base: buttons, state: { occluded: false } })).toThrow('evidence provider');
  });
  it('cascades accessibility id before label and matches semantic fields separately', () => {
    const s = snapshot();
    expect(evaluate(s, { op: 'match', by: 'accessibilityName', value: 'save' }).map(n => n.runtimeId)).toEqual(['@ios-2']);
    expect(evaluate(s, { op: 'match', by: 'semantic', value: { kind: 'regex', source: '^save$', flags: 'i' } })).toHaveLength(2);
    expect(evaluate(s, { op: 'match', by: 'text', value: { kind: 'string', value: 'av', exact: false } })).toHaveLength(2);
  });
  it('uses tree preorder for nth/first and geometry for directional picks', () => {
    const s = snapshot(); s.nodes.reverse();
    const base = match('type', 'Button');
    expect(evaluate(s, { op: 'index', base, index: 0 })[0]?.runtimeId).toBe('@ios-2');
    expect(evaluate(s, { op: 'pick', base, strategy: 'last' })[0]?.runtimeId).toBe('@ios-4');
    expect(evaluate(s, { op: 'pick', base, strategy: 'bottommost' })[0]?.runtimeId).toBe('@ios-2');
    expect(evaluate(s, { op: 'pick', base, strategy: 'topmost' })[0]?.runtimeId).toBe('@ios-4');
  });
  it('rejects malformed graphs/ASTs and unsafe regex features even for empty snapshots', () => {
    const s = snapshot();
    s.nodes[1]!.parent = s.nodes[1]!.ref;
    expect(() => indexObservation(s)).toThrow();
    const empty = snapshot(); empty.nodes = []; empty.roots = [];
    expect(() => evaluate(empty, { op: 'match', by: 'text', value: { kind: 'regex', source: '(a)\\1' } })).toThrow();
    expect(() => evaluate(empty, { op: 'match', by: 'text', value: { kind: 'regex', source: 'x', flags: 'g' } })).toThrow('flags');
    expect(() => evaluate(empty, { op: 'wat' } as never)).toThrow('Unknown');
    let deep: Selector = { op: 'all' }; for (let i = 0; i < 18; i++) deep = { op: 'index', base: deep, index: 0 };
    expect(() => evaluate(empty, deep)).toThrow('budget');
  });
  it('exposes offline queries, checks strict count before pagination and rejects foreign references', async () => {
    const runtime = new Runtime('offline', [queryPlugin()]); hosts.push(runtime); await runtime.start();
    const service = runtime.service(query)!; const s = snapshot();
    expect(service.find(s, match('text', 'Save'), { limit: 1 })).toMatchObject({ total: 2, nodes: [expect.anything()] });
    expect(() => service.find(s, match('text', 'Save'), { strict: true, limit: 1 })).toThrow('exactly one');
    expect(() => service.find(s, match('text', 'absent'), { strict: true })).toThrow('exactly one');
    const one = service.find(s, match('testId', 'save'), { strict: true }).nodes[0]!;
    expect(service.detail(s, one.ref).runtimeId).toBe('@ios-2');
    expect(() => service.detail(s, 'other/n0')).toThrow('another snapshot');
    expect(service.atPoint(s, 20, 310)).toMatchObject({ basis: 'geometry-only', candidates: [expect.anything(), expect.anything()] });
    one.text = 'changed'; expect(service.detail(s, one.ref).text).toBe('Save');
  });
});
