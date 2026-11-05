import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

function setup(provider) {
  const cache = new Map();
  const data = loadArkTs(new URL('../library/src/main/ets/ViewDataProvider.ets', import.meta.url), {}, cache);
  const { HierarchyCollector } = loadArkTs(new URL('../library/src/main/ets/hierarchy/HierarchyCollector.ets', import.meta.url), {}, cache);
  if (provider) data.ViewDataProviderRegistry.register(provider);
  const context = new data.ViewDataCaptureContext();
  return { collector: HierarchyCollector, context, capture: data.ViewDataProviderRegistry.openCapture(context) };
}
const native = (id, type, attached = true) => ({
  getUniqueId: () => id, getNodeType: () => type, isAttached: () => attached,
});
const tree = children => ({ $type: 'root', $resolution: 1, width: 200, height: 200, $children: children });
const item = (id, type = 'Column', children = []) => ({
  $ID: id, $type: type, $rect: '[0,0],[200,100]', $attrs: { id: 'repeated-id' }, $children: children,
});

test('provider receives verified native identity and pre-order capture ancestry in full snapshots', () => {
  const calls = [];
  const s = setup({ openCapture: () => ({ associatedData(node) {
    calls.push({ id: node.uniqueId, oid: node.oid, ancestors: Array.from(node.ancestorOids) });
    return node.uniqueId === 22 ? { categories: [{ name: '业务数据', fields: { comp_id: 42 } }], scope: 'subtree' } : undefined;
  }, close() {} }) });
  const ui = { getFrameNodeByUniqueId: id => native(id, id === 22 ? 'Column' : 'Text') };
  const roots = s.collector.collect(false, tree([item(22, 'Column', [item(23, 'Text')])]), 100000, ui, 0, 0, s.capture);
  s.capture.close();
  assert.deepEqual(calls, [
    { id: 22, oid: 100002, ancestors: [100001] },
    { id: 23, oid: 100003, ancestors: [100001, 100002] },
  ]);
  const owner = roots[0].subitems[0];
  assert.equal(owner.associatedData[0].fields.comp_id, 42);
  assert.equal(owner.associatedDataScope, 'subtree');
  assert.equal(owner.subitems[0].associatedData, undefined);
  assert.equal(s.context.associatedNodes, 1);
  assert.equal(s.context.nativeBindings, 2);
});

test('missing, detached, wrong-type and nonnumeric identities never reach business providers', () => {
  const queried = [];
  const s = setup({ openCapture: () => ({ associatedData(node) { queried.push(node.uniqueId); }, close() {} }) });
  const ui = { getFrameNodeByUniqueId: id => {
    if (id === 33) return native(id, 'WrongType');
    if (id === 44) return native(id, 'Column', false);
    if (id === 55) return undefined;
    return native(id, 'Column');
  } };
  s.collector.collect(false, tree([item('22'), item(33), item(44), item(55), item(66)]), 0, ui, 0, 0, s.capture);
  s.capture.close(); assert.deepEqual(queried, [66]);
  assert.equal(s.context.nativeBindingMisses, 5);
});

test('each window resolves its own native nodes while capture oids stay disjoint', () => {
  const calls = [];
  const s = setup({ openCapture: () => ({ associatedData(node) {
    calls.push({ window: node.uiContext.label, oid: node.oid });
    return { categories: [{ name: '页面信息', fields: { window: node.uiContext.label } }], scope: 'self' };
  }, close() {} }) });
  const makeWindow = id => {
    const ui = { label: id, getFilteredInspectorTree: () => JSON.stringify(tree([item(22)])),
      getFrameNodeByUniqueId: uniqueId => native(uniqueId, 'Column') };
    return { getWindowProperties: () => ({ id, touchable: true, windowRect: { left: 0, top: 0 } }), getUIContext: () => ui };
  };
  const roots = s.collector.collectWindows([makeWindow(1), makeWindow(2)], false, s.capture);
  s.capture.close(); assert.deepEqual(calls.map(c => c.window), [1, 2]);
  assert.notEqual(calls[0].oid, calls[1].oid);
  assert.equal(roots[0].subitems[0].associatedData[0].fields.window, 1);
  assert.equal(roots[1].subitems[0].associatedData[0].fields.window, 2);
});

test('a later ordinary hit-test collection does not retain the previous capture session', () => {
  let queries = 0;
  const s = setup({ openCapture: () => ({ associatedData() { queries++; }, close() {} }) });
  const ui = { getFrameNodeByUniqueId: id => native(id, 'Column') };
  s.collector.collect(false, tree([item(22)]), 0, ui, 0, 0, s.capture);
  s.collector.collect(false, tree([item(22)]), 0, ui);
  assert.equal(queries, 1); s.capture.close();
});


test('minimal collection ignores a supplied provider capture and preserves semantic nodes', () => {
  let queries = 0, bindings = 0;
  const s = setup({ openCapture: () => ({ associatedData() { queries++; }, close() {} }) });
  const ui = { getFrameNodeByUniqueId: id => { bindings++; return native(id, 'Text'); } };
  const text = item(23, 'Text'); text.$attrs.content = 'visible title';
  const roots = s.collector.collect(true, tree([item(22, 'Column', [text])]), 0, ui, 0, 0, s.capture);
  s.capture.close();
  assert.equal(roots[0].subitems[0].subitems[0].text, 'visible title');
  assert.equal(roots[0].subitems[0].associatedData, undefined);
  assert.equal(queries, 0); assert.equal(bindings, 0);
  assert.equal(s.context.nativeBindings, 0); assert.equal(s.context.nativeBindingMisses, 0);
});

test('minimal and full captures without providers reuse the same empty ancestry through deep trees', () => {
  for (const minimal of [true, false]) {
    const s = setup();
    const ancestry = [];
    const convert = s.collector.convertNode;
    s.collector.convertNode = function (...args) {
      if (args[3] !== undefined) ancestry.push(args[3]);
      return convert.apply(this, args);
    };
    let node = item(500, 'Text'); node.$attrs.content = 'deep leaf';
    for (let id = 499; id >= 1; id--) node = item(id, 'Column', [node]);
    const roots = s.collector.collect(minimal, tree([node]), 0, undefined, 0, 0, s.capture);
    assert.equal(roots.length, 1); assert.equal(ancestry.length, 500);
    assert.equal(new Set(ancestry).size, 1); assert.equal(ancestry[0].length, 0);
    s.capture.close();
  }
});
