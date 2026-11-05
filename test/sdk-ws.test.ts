import { once } from 'node:events';
import WebSocket, { WebSocketServer } from 'ws';
import { afterEach, describe, expect, it } from 'vitest';
import { sdkConnection } from '../src/contracts/sdk.js';
import { sdkPlugin } from '../src/plugins/sdk-ws/index.js';
import { Runtime } from '../src/runtime/host.js';

const info = { deviceType: 'ios', appBundleId: 'test.fixture', stableDeviceId: 'fixture', screenWidth: 390, screenHeight: 844, screenScale: 3, extension: { preserved: true } };
const cleanup: Array<() => Promise<unknown>> = [];
afterEach(async () => { for (const dispose of cleanup.splice(0).reverse()) await dispose(); });
async function fixture(handler: (ws: WebSocket, request: { tag: number; method: string; params: Record<string, unknown> }) => void) {
  const server = new WebSocketServer({ host: '127.0.0.1', port: 0 });
  await once(server, 'listening');
  cleanup.push(async () => { for (const ws of server.clients) ws.terminate(); await new Promise<void>(resolve => server.close(() => resolve())); });
  server.on('connection', ws => ws.on('message', data => {
    const request = JSON.parse(data.toString());
    if (request.method === 'getDeviceInfo') ws.send(JSON.stringify({ type: 'response', tag: request.tag, result: info }));
    else handler(ws, request);
  }));
  const address = server.address();
  if (typeof address === 'string' || !address) throw new Error('No address');
  return { url: `ws://127.0.0.1:${address.port}`, server };
}
async function start(url: string, options: { maxPending?: number } = {}) {
  const runtime = new Runtime('sdk-test', [sdkPlugin({ url, ...options })]);
  cleanup.push(() => runtime.stop());
  await runtime.start();
  return { runtime, sdk: runtime.service(sdkConnection)! };
}

describe('SDK WebSocket plugin', () => {
  it('reads actual frames, correlates out-of-order replies and preserves identity fields', async () => {
    const peer = await fixture((ws, req) => setTimeout(() => ws.send(JSON.stringify({ type: 'response', tag: req.tag, result: req.params })), req.params.slow ? 20 : 0));
    const { sdk } = await start(peer.url);
    const slow = sdk.read('getViewDetail', { slow: true });
    expect(await sdk.read('getViewDetail', { fast: true })).toEqual({ fast: true });
    expect(await slow).toEqual({ slow: true });
    const result = sdk.describe();
    expect(result).toMatchObject({ connected: true, pending: 0, identity: info });
    result.identity.extension = null;
    expect(sdk.describe().identity.extension).toEqual({ preserved: true });
  });
  it('cancels before dispatch and removes in-flight cancellation and timeout records', async () => {
    let sent = 0;
    const peer = await fixture(() => { sent++; });
    const { sdk } = await start(peer.url);
    await expect(sdk.read('getViewDetail', {}, { signal: AbortSignal.abort() })).rejects.toMatchObject({ code: 'E_CANCELLED' });
    expect(sent).toBe(0);
    const abort = new AbortController();
    const pending = sdk.read('getViewDetail', {}, { signal: abort.signal });
    abort.abort();
    await expect(pending).rejects.toMatchObject({ code: 'E_CANCELLED' });
    await expect(sdk.read('getViewDetail', {}, { timeoutMs: 15 })).rejects.toMatchObject({ code: 'E_SDK_TIMEOUT' });
    expect(sdk.describe().pending).toBe(0);
  });
  it('bounds pending requests and rejects mutation methods before sending', async () => {
    const peer = await fixture(() => {});
    const { sdk } = await start(peer.url, { maxPending: 1 });
    const abort = new AbortController();
    const pending = sdk.read('getViewDetail', {}, { signal: abort.signal });
    await expect(sdk.read('getViewDetail')).rejects.toMatchObject({ code: 'E_SDK_BUSY' });
    await expect(sdk.read('inputCommand' as never)).rejects.toMatchObject({ code: 'E_SDK_METHOD' });
    abort.abort(); await expect(pending).rejects.toMatchObject({ code: 'E_CANCELLED' });
  });
  it('rejects outstanding work on disconnect and never replays it', async () => {
    let calls = 0;
    const peer = await fixture(ws => { calls++; ws.close(); });
    const { sdk } = await start(peer.url);
    await expect(sdk.read('getViewDetail')).rejects.toMatchObject({ code: 'E_SDK_CLOSED' });
    expect(sdk.describe()).toMatchObject({ pending: 0, connected: false });
    await expect(sdk.read('getViewDetail')).rejects.toMatchObject({ code: 'E_SDK_CLOSED' });
    expect(calls).toBe(1);
  });
  it('preserves SDK errors and rejects malformed protocol responses', async () => {
    const peer = await fixture((ws, req) => ws.send(req.params.bad ? '{bad json' : JSON.stringify({ type: 'response', tag: req.tag, error: { code: 'E_NOT_SUPPORTED', message: 'Unsupported here' } })));
    const { sdk } = await start(peer.url);
    await expect(sdk.read('getViewDetail')).rejects.toMatchObject({ code: 'E_NOT_SUPPORTED' });
    await expect(sdk.read('getViewDetail', { bad: true })).rejects.toMatchObject({ code: 'E_SDK_PROTOCOL' });
    expect(sdk.describe().pending).toBe(0);
  });
  it('closes resources on disable and assigns a new connection epoch after restart', async () => {
    const peer = await fixture(() => {});
    const { runtime, sdk } = await start(peer.url);
    const epoch = sdk.describe().sessionId;
    const pending = sdk.read('getViewDetail').catch(error => error);
    await runtime.setEnabled('builtin.sdk-ws', false);
    expect(await pending).toMatchObject({ code: 'E_SDK_CLOSED' });
    expect(runtime.snapshot().plugins[0]?.resources).toEqual([]);
    expect(() => sdk.describe()).toThrow('Stale service');
    await runtime.setEnabled('builtin.sdk-ws', true);
    expect(runtime.service(sdkConnection)!.describe().sessionId).not.toBe(epoch);
  });
  it('rolls back connection resources when SDK identity fails validation', async () => {
    const peer = await fixture(() => {});
    peer.server.removeAllListeners('connection');
    peer.server.on('connection', ws => ws.on('message', data => ws.send(JSON.stringify({ type: 'response', tag: JSON.parse(data.toString()).tag, result: {} }))));
    const runtime = new Runtime('invalid-sdk', [sdkPlugin({ url: peer.url })]);
    cleanup.push(() => runtime.stop());
    await expect(runtime.start()).rejects.toMatchObject({ code: 'E_SDK_IDENTITY' });
    expect(runtime.snapshot().plugins[0]?.resources).toEqual([]);
  });
});
