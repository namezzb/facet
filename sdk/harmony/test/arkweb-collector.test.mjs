import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

const url = new URL('../library/src/main/ets/hierarchy/ArkWebCollector.ets', import.meta.url);
const root = { id: 1, tag: 'input', x: 10, y: 20, w: 80, h: 30, children: [], domId: 'input', val: '', ph: 'hint', foc: false, editable: true };
const payload = { root, dpr: 4, count: 1, truncated: false, ms: 1 };
const host = { x: 30, y: 50, width: 200, height: 300 };

test('registered ArkWeb data maps CSS geometry into its host and preserves explicit input state', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const cleanup = collector.register('web', { getWebId: () => 1, runJavaScript: async () => JSON.stringify(payload) });
  await collector.prefetch();
  const item = collector.subtree('web', host, 2)[0];
  assert.deepEqual(JSON.parse(JSON.stringify(item.frame)), { x: 50, y: 90, width: 160, height: 60 });
  assert.equal(item.source, 'webview'); assert.equal(item.value, ''); assert.equal(item.focused, false);
  assert.equal(item.placeholder, 'hint'); assert.equal(item.editable, true);
  cleanup(); assert.equal(collector.subtree('web', host, 2), null);
});

test('controller identity changes and late unregistration cannot graft stale DOM', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  let webId = 1;
  const controller = { getWebId: () => webId, runJavaScript: async () => JSON.stringify(payload) };
  const oldCleanup = collector.register('web', controller);
  collector.register('web', controller); oldCleanup();
  await collector.prefetch(); assert(collector.subtree('web', host, 2));
  webId = 2; await collector.prefetch(); assert.equal(collector.subtree('web', host, 2), null);
});

test('re-registering the same controller reuses its identity space instead of burning a namespace slot', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const controller = { getWebId: () => 1, runJavaScript: async () => JSON.stringify(payload) };
  collector.register('web', controller);
  await collector.prefetch();
  const first = collector.subtree('web', host, 2)[0].oid;
  // namespace 只增不减，槽位上限 1024；SPA 壳内反复创建/销毁 WebView 时，如果每次重注册
  // 都吃一个槽，长跑应用最终会在 register() 抛错。同 id + 同 controller 复用同一段 oid。
  for (let i = 0; i < 2000; i++) collector.register('web', controller);
  await collector.prefetch();
  assert.equal(collector.subtree('web', host, 2)[0].oid, first, '重复注册不应换掉身份区段');
});

test('multiple controllers have disjoint DOM identities and duplicate host ids are rejected', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const make = id => ({ getWebId: () => id, runJavaScript: async () => JSON.stringify(payload) });
  collector.register('a', make(1)); collector.register('b', make(2));
  assert.throws(() => collector.register('a', make(3)), /already registered/);
  await collector.prefetch(); assert.notEqual(collector.subtree('a', host, 2)[0].oid, collector.subtree('b', host, 2)[0].oid);
});


test('CSS hidden box keeps self-only visibility and its visible descendant', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const page = { ...payload, root: { ...root, visibility: 'hidden', children: [{ ...root, id: 2, visibility: 'visible' }] } };
  collector.register('visibility', { getWebId: () => 5, runJavaScript: async () => JSON.stringify(page) });
  await collector.prefetch();
  const item = collector.subtree('visibility', host, 2)[0];
  assert.equal(item.isHidden, true); assert.equal(item.visibilityScope, 'self');
  assert.equal(item.subitems[0].isHidden, false);
});

test('walk.js 发的长按/选中/滚动状态照样搬过来，不因平台而少（314 §3.5）', async () => {
  // 同一份 sdk/shared/webview/walk.js 三端共用。Android 的 WebViewTreeParser 搬 11 个 state
  // 字段，这里此前只搬了 5 个（click/en/foc/focusable/editable），于是同一个网页在两端
  // 得到的 ViewState 不同 —— longClick / selected / scrollable / scrollDirection 全丢。
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const node = {
    id: 1, tag: 'div', x: 0, y: 0, w: 100, h: 100, children: [],
    lclick: true, sel: true, scrollable: true, sd: 'horizontal',
  };
  collector.register('states', {
    getWebId: () => 7,
    runJavaScript: async () => JSON.stringify({ root: node, dpr: 1, count: 1, truncated: false, ms: 1 }),
  });
  await collector.prefetch();
  const item = collector.subtree('states', host, 1)[0];
  assert.equal(item.longClick, true);
  assert.equal(item.selected, true);
  assert.equal(item.scrollable, true);
  assert.equal(item.scrollDirection, 'horizontal');
});

test('walk.js 没发的状态保持未采集，不补成 false（314 §3.1）', async () => {
  const { ArkWebCollector: collector } = loadArkTs(url);
  collector.setEnabled(true);
  const node = { id: 1, tag: 'div', x: 0, y: 0, w: 100, h: 100, children: [] };
  collector.register('bare', {
    getWebId: () => 8,
    runJavaScript: async () => JSON.stringify({ root: node, dpr: 1, count: 1, truncated: false, ms: 1 }),
  });
  await collector.prefetch();
  const item = collector.subtree('bare', host, 1)[0];
  for (const key of ['longClick', 'selected', 'scrollable', 'scrollDirection', 'enabled', 'focused']) {
    assert.equal(item[key], undefined, `${key} 未采集时不应有值`);
  }
});
