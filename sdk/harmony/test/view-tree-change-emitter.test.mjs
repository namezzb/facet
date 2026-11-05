import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

function fixture(contextFailures = 0) {
  let now = 1000;
  let nextTimer = 1;
  const timers = new Map();
  const callbacks = new Map();
  const observer = {
    on(type, callback) {
      const list = callbacks.get(type) ?? new Set();
      list.add(callback);
      callbacks.set(type, list);
    },
    off(type, callback) { callbacks.get(type)?.delete(callback); },
    fire(type) { for (const callback of callbacks.get(type) ?? []) callback(); },
    count(type) { return callbacks.get(type)?.size ?? 0; },
  };
  const windowCallbacks = new Set();
  const win = {
    getUIContext: () => {
      if (contextFailures-- > 0) throw Error('Uicontent is nullptr');
      return { getUIObserver: () => observer };
    },
    on: (_type, callback) => windowCallbacks.add(callback),
    off: (_type, callback) => windowCallbacks.delete(callback),
  };
  const Clock = class extends Date { static now() { return now; } };
  const context = {
    Date: Clock,
    modules: { '@kit.ArkUI': { window: { WindowEventType: {
      WINDOW_ACTIVE: 1, WINDOW_SHOWN: 2, WINDOW_DESTROYED: 3,
    } } } },
    setTimeout(callback, delay) {
      const id = nextTimer++;
      timers.set(id, { at: now + delay, callback });
      return id;
    },
    clearTimeout: (id) => timers.delete(id),
  };
  const { ViewTreeChangeEmitter: emitter } = loadArkTs(
    new URL('../library/src/main/ets/ViewTreeChangeEmitter.ets', import.meta.url), context);
  return { emitter, observer, win, windowCallbacks, advance(ms) {
    now += ms;
    for (const [id, timer] of [...timers]) {
      if (timer.at <= now) { timers.delete(id); timer.callback(); }
    }
  } };
}

test('ArkUI layout and page changes wake once immediately, then coalesce within 100ms', () => {
  const f = fixture();
  const events = [];
  f.emitter.configure((_name, data) => events.push(data));
  f.emitter.bindWindow(f.win);
  f.advance(200);
  events.length = 0;
  f.advance(100);

  f.observer.fire('didLayout');
  f.observer.fire('navDestinationUpdate');
  f.observer.fire('routerPageUpdate');
  assert.equal(events.length, 1);
  assert.equal(events[0].reason, 'layout');
  f.advance(100);
  assert.equal(events.length, 2);
  assert.equal(events[1].reason, 'navigation');
  assert.equal(events[1].seq, events[0].seq + 1);
  f.emitter.dispose();
});

test('rebinding is idempotent and stop removes ArkUI and window listeners', () => {
  const f = fixture();
  const events = [];
  f.emitter.configure((_name, data) => events.push(data));
  f.emitter.bindWindow(f.win);
  f.emitter.bindWindow(f.win);
  assert.equal(f.observer.count('didLayout'), 1);
  assert.equal(f.windowCallbacks.size, 1);

  f.emitter.dispose();
  assert.equal(f.observer.count('didLayout'), 0);
  assert.equal(f.observer.count('navDestinationUpdate'), 0);
  assert.equal(f.observer.count('routerPageUpdate'), 0);
  assert.equal(f.windowCallbacks.size, 0);
  const afterStop = events.length;
  f.observer.fire('didLayout');
  f.advance(200);
  assert.equal(events.length, afterStop);
});

test('an early window gets its observer after UI content becomes available', () => {
  const f = fixture(2);
  const events = [];
  f.emitter.configure((_name, data) => events.push(data));
  f.emitter.bindWindow(f.win);
  assert.equal(f.observer.count('didLayout'), 0);
  f.advance(100);
  assert.equal(f.observer.count('didLayout'), 0);
  f.advance(100);
  assert.equal(f.observer.count('didLayout'), 1);
  f.advance(100);
  const before = events.length;
  f.observer.fire('didLayout');
  f.advance(100);
  assert.ok(events.length > before);
  f.emitter.dispose();
});
