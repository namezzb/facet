import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

function api() { return loadArkTs(new URL('../library/src/main/ets/ViewDataProvider.ets', import.meta.url)); }
const node = { oid: 100004, uniqueId: 22, ancestorOids: [100001] };

test('a capture opens once, first owner wins, and registration is idempotent', () => {
  const a = api(); let opened = 0, closed = 0, secondQueries = 0;
  const provider = { openCapture() { opened++; return {
    associatedData: () => ({ categories: [{ name: '业务数据', fields: { comp_id: 5 } }], scope: 'subtree' }),
    close() { closed++; },
  }; } };
  a.ViewDataProviderRegistry.register(provider);
  a.ViewDataProviderRegistry.register(provider);
  a.ViewDataProviderRegistry.register({ openCapture: () => ({
    associatedData() { secondQueries++; return undefined; }, close() {},
  }) });
  const ctx = new a.ViewDataCaptureContext(); const capture = a.ViewDataProviderRegistry.openCapture(ctx);
  assert.equal(capture.query(node).scope, 'subtree');
  capture.close(); capture.close();
  assert.equal(opened, 1); assert.equal(closed, 1); assert.equal(secondQueries, 0);
  assert.equal(capture.query(node), undefined); assert.equal(capture.enabled, false);
});

test('open/query/close failures are isolated and do not prevent another provider', () => {
  const a = api(); let healthyClosed = false;
  a.ViewDataProviderRegistry.register({ openCapture() { throw Error('open failed'); } });
  a.ViewDataProviderRegistry.register({ openCapture: () => ({
    associatedData() { throw Error('query failed'); }, close() { throw Error('close failed'); },
  }) });
  a.ViewDataProviderRegistry.register({ openCapture: () => ({
    associatedData: () => ({ categories: [{ name: '页面信息', fields: { page_id: 1 } }], scope: 'self' }),
    close() { healthyClosed = true; },
  }) });
  const ctx = new a.ViewDataCaptureContext(); const capture = a.ViewDataProviderRegistry.openCapture(ctx);
  assert.equal(capture.query(node).categories[0].fields.page_id, 1);
  capture.close(); assert.equal(healthyClosed, true); assert.equal(ctx.providerFailures, 3);
});

test('shared payloads distinguish levels and different data with the same business id', () => {
  const a = api(); const ctx = new a.ViewDataCaptureContext();
  const raw = JSON.stringify({ id: 7, data: { enabled: false, count: 0, tags: ['首页'] } });
  const first = ctx.shareJson('comp', raw);
  assert.equal(ctx.shareJson('comp', raw), first);
  assert.notEqual(ctx.shareJson('page', raw), first);
  assert.notEqual(ctx.shareJson('comp', '{"id":7,"data":{"count":2}}'), first);
  assert.deepEqual(JSON.parse(JSON.stringify(ctx.sharedData[first])), JSON.parse(raw));
  assert.equal(ctx.shareJson('comp', '[]'), undefined);
  assert.equal(ctx.shareJson('comp', 'null'), undefined);
  assert.equal(ctx.shareJson('comp', 'broken'), undefined);
  assert.equal(Object.keys(ctx.sharedData).length, 3);
  const next = new a.ViewDataCaptureContext(); assert.equal(Object.keys(next.sharedData).length, 0);
});

test('inline fields are detached from live model mutation and later captures refresh', () => {
  const a = api(); const fields = { item_id: 1, nested: { title: 'before' } };
  a.ViewDataProviderRegistry.register({ openCapture: () => ({
    associatedData: () => ({ categories: [{ name: 'Item 服务端数据', fields }], scope: 'subtree' }), close() {},
  }) });
  const first = a.ViewDataProviderRegistry.openCapture(new a.ViewDataCaptureContext());
  const old = first.query(node); first.close(); fields.nested.title = 'after';
  const second = a.ViewDataProviderRegistry.openCapture(new a.ViewDataCaptureContext());
  assert.equal(old.categories[0].fields.nested.title, 'before');
  assert.equal(second.query(node).categories[0].fields.nested.title, 'after'); second.close();
});

test('JSON parsing is capture-local, negative results are counted once, and closed contexts reject late writes', () => {
  const a = api(); const ctx = new a.ViewDataCaptureContext();
  assert.equal(ctx.parseJson('invalid'), undefined);
  assert.equal(ctx.parseJson('invalid'), undefined);
  assert.equal(ctx.invalidJsonCount, 1);
  const raw = '{"id":0,"nested":{"enabled":false}}';
  assert.equal(ctx.parseJson(raw), ctx.parseJson(raw));
  const key = ctx.shareJson('comp', raw);
  ctx.finish();
  assert.equal(ctx.parseJson(raw), undefined);
  assert.equal(ctx.shareJson('comp', '{"id":1}'), undefined);
  assert.equal(ctx.sharedData[key].id, 0);
  assert.equal(Object.keys(ctx.sharedData).length, 1);
});

test('invalid scopes and unresolved references cannot attach misleading data', () => {
  for (const contribution of [
    { categories: [{ name: '坏数据', fields: {} }], scope: 'all' },
    { categories: [{ name: '坏引用', ref: 'comp:missing' }], scope: 'subtree' },
    { categories: [{ name: '数组', fields: [1, 2] }], scope: 'self' },
  ]) {
    const a = api(); const ctx = new a.ViewDataCaptureContext();
    a.ViewDataProviderRegistry.register({ openCapture: () => ({ associatedData: () => contribution, close() {} }) });
    const capture = a.ViewDataProviderRegistry.openCapture(ctx);
    assert.equal(capture.query(node), undefined); assert.equal(ctx.associatedNodes, 0);
    assert.equal(ctx.providerFailures, 1); capture.close();
  }
});
