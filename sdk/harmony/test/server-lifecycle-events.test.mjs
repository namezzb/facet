import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadArkTs } from './arkts-module.mjs';

const url = new URL('../library/src/main/ets/transport/ServerLifecycleEvents.ets', import.meta.url);

/** 每条用例一份新的 EventStore 单例（模块缓存按 loadArkTs 调用隔离）。 */
function load() {
  const cache = new Map();
  const { ServerLifecycleEvents } = loadArkTs(url, {}, cache);
  const { EventStore } = loadArkTs(new URL('../library/src/main/ets/EventStore.ets', import.meta.url), {}, cache);
  // 沙箱里建的对象原型不同，转一道 JSON 再比
  const events = () => JSON.parse(JSON.stringify(EventStore.shared().list().map((e) => ({
    tag: e.tag, params: Object.fromEntries(e.params.map((p) => [p.key, p.value])),
  }))));
  return { ServerLifecycleEvents, events };
}

test('事件名与 Android / iOS 一致：工具按一套名字查三端', () => {
  const { ServerLifecycleEvents: E } = load();
  assert.deepEqual(
    [...[E.LISTENING, E.BIND_FAILED, E.ACCEPT_LOOP_EXITED, E.SUSPENDED, E.RESUME, E.START_SKIPPED]],
    ['facet.server.listening', 'facet.server.bindFailed', 'facet.server.acceptLoopExited',
      'facet.server.suspended', 'facet.server.resume', 'facet.server.startSkipped'],
  );
});

test('回前台：skipped 带当时认为还在听的端口，starting / alreadyResuming 不带', () => {
  const { ServerLifecycleEvents: E, events } = load();
  E.resume('skipped', 47310);
  E.resume('starting');
  E.resume('alreadyResuming');
  assert.deepEqual(events(), [
    { tag: E.RESUME, params: { action: 'skipped', port: 47310 } },
    { tag: E.RESUME, params: { action: 'starting' } },
    { tag: E.RESUME, params: { action: 'alreadyResuming' } },
  ]);
});

test('退后台：让出端口时记端口；API 20 以下关不掉监听时记没让出与原因', () => {
  const { ServerLifecycleEvents: E, events } = load();
  E.suspended(47310, true, true);
  E.suspended(47310, true, false, 'tcp-server-close-unavailable (API 18)');
  assert.deepEqual(events(), [
    { tag: E.SUSPENDED, params: { hadSocket: true, releasedPort: true, port: 47310 } },
    { tag: E.SUSPENDED, params: { hadSocket: true, releasedPort: false, port: 47310, reason: 'tcp-server-close-unavailable (API 18)' } },
  ]);
});

test('绑端口失败记端口段与异常；监听关掉记是否 stop、关没关、是否退后台', () => {
  const { ServerLifecycleEvents: E, events } = load();
  E.bindFailed(47310, 47319, new Error('port 47319 is already served by another process'));
  E.acceptLoopExited(47310, false, true, true);
  E.listening(47311);
  E.startSkipped('alreadyRunning');
  assert.deepEqual(events(), [
    { tag: E.BIND_FAILED, params: { portStart: 47310, portEnd: 47319, error: 'Error: port 47319 is already served by another process' } },
    { tag: E.ACCEPT_LOOP_EXITED, params: { port: 47310, stopped: false, socketClosed: true, backgrounded: true } },
    { tag: E.LISTENING, params: { port: 47311 } },
    { tag: E.START_SKIPPED, params: { reason: 'alreadyRunning' } },
  ]);
});
