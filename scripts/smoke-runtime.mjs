import assert from 'node:assert/strict';
import { fork } from 'node:child_process';
import { once } from 'node:events';

const child = fork(new URL('../dist/main.js', import.meta.url), ['--port', '0'], { stdio: ['ignore', 'pipe', 'pipe', 'ipc'] });
let errors = '';
child.stderr.on('data', chunk => { errors += chunk; });
const exited = once(child, 'exit');
const timer = setTimeout(() => child.kill('SIGTERM'), 15000);
try {
  const state = await Promise.race([
    once(child, 'message').then(([message]) => message),
    exited.then(() => { throw new Error(`Runtime exited before readiness: ${errors}`); }),
  ]);
  const request = async (path, init) => {
    const response = await fetch(state.url + path, { ...init, signal: AbortSignal.timeout(3000) });
    assert.equal(response.status, 200, `${path}: ${await response.clone().text()}`);
    return response.json();
  };
  assert.equal((await request('/api/status')).ready, true);
  assert.equal((await request('/api/example')).value.text, '插件调用已连通');
  const toggle = enabled => request('/api/plugins/example.clock', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ enabled }),
  });
  const paused = await toggle(false);
  assert.deepEqual(paused.plugins.find(p => p.id === 'example.clock').resources, []);
  assert.equal(paused.plugins.find(p => p.id === 'example.message').state, 'blocked');
  const resumed = await toggle(true);
  assert.equal(resumed.ready, true);
  assert.equal(resumed.plugins.find(p => p.id === 'example.message').generation, 2);
  await request('/api/shutdown', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Runtime-Token': state.shutdownToken }, body: '{}' });
  const [code] = await exited;
  assert.equal(code, 0, errors);
  console.log('PASS runtime instance: service call → dependency stop/cleanup → recovery → graceful exit');
} finally {
  clearTimeout(timer);
  if (child.exitCode === null && child.signalCode === null) { child.kill('SIGTERM'); await exited; }
}
