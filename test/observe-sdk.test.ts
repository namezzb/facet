import { afterEach, describe, expect, it } from 'vitest';
import { normalizeSdk, type CaptureMetadata } from '../src/plugins/observe-sdk/normalize.js';
import { observeSdkPlugin } from '../src/plugins/observe-sdk/index.js';
import { Runtime } from '../src/runtime/host.js';
import { decodeSdkIdentity, sdkConnection } from '../src/contracts/sdk.js';
import { observations } from '../src/contracts/observation.js';

const info = { deviceType: 'ios', appBundleId: 'fixture', stableDeviceId: 'device', screenWidth: 400, screenHeight: 800, screenScale: 3 };
const capture: CaptureMetadata = { id: 'snapshot', sessionId: 'session', identity: info, mode: 'full', startedAt: '2026-01-01T00:00:00Z', completedAt: '2026-01-01T00:00:01Z' };
const leaf = { cls: 'Text', oid: 2, source: 'virtual', frame: { x: 45, y: 60, width: 80, height: 20 }, text: 'Hello', click: false, associatedData: { custom: { value: 1 } }, subitems: [] };
const wire = { displayItems: [{ cls: 'UIWindow', oid: 1, frame: { x: 10, y: 20, width: 300, height: 500 }, subitems: [leaf] }], sharedAssociatedData: { shared: { key: 'preserved' } }, treeReadiness: 'ready', stateCoverage: { unknown: true } };
const hosts: Runtime[] = [];
afterEach(async () => { for (const host of hosts.splice(0)) await host.stop(); });

describe('iOS observation', () => {
  it('validates shared SDK identity fields before accepting screen metadata', () => {
    expect(decodeSdkIdentity(info)).toEqual(info);
    expect(() => decodeSdkIdentity({ ...info, screenScale: 0 })).toThrow('required');
    expect(() => decodeSdkIdentity([])).toThrow('object');
  });
  it('preserves source/host association, screen coordinates, unknown states and all raw fields', () => {
    const result = normalizeSdk(wire, capture);
    expect(result.nodes[1]).toMatchObject({ runtimeId: '@ios-virtual-2', hostRuntimeId: '@ios-1', parent: 'snapshot/n0', frame: leaf.frame, state: { clickable: false, enabled: null, localHidden: null }, attributes: { associatedData: leaf.associatedData } });
    expect(result.nodes[0]?.children).toEqual(['snapshot/n1']);
    expect(result.metadata.sharedAssociatedData).toEqual(wire.sharedAssociatedData);
    expect(result.nodes[1]?.attributes).not.toHaveProperty('subitems');
    result.nodes[1]!.attributes.associatedData = null;
    expect(leaf.associatedData).toEqual({ custom: { value: 1 } });
  });
  it('does not infer readiness or geometry when absent', () => {
    const result = normalizeSdk({ displayItems: [{ cls: 'Unknown', subitems: [] }] }, capture);
    expect(result.readiness).toBe('unknown');
    expect(result.nodes[0]).toMatchObject({ frame: null, runtimeId: null });
  });
  it('rejects wrong platform/schema, unsupported geometry and capture limits', () => {
    expect(() => normalizeSdk(wire, { ...capture, identity: { ...info, deviceType: 'unsupported' } })).toThrow('Unsupported');
    expect(() => normalizeSdk({ tree: {} }, capture)).toThrow('displayItems');
    expect(() => normalizeSdk(wire, capture, 1)).toThrow('budget');
    expect(() => normalizeSdk({ displayItems: [{ cls: 'View', subitems: [], frameIsRelative: true }] }, capture)).toThrow('Relative');
  });
  it('bounds memory, keeps snapshots immutable and clears them when the provider unloads', async () => {
    const runtime = new Runtime('observe', [
      { id: 'sdk-fixture', title: '', description: '', requires: [], provides: [sdkConnection], load: async () => ({ activate(ctx) {
        ctx.provide(sdkConnection, { describe: () => ({ sessionId: 'fixture-session', identity: info, connected: true, pending: 0 }), read: async method => method === 'getDeviceInfo' ? { ...info, screenWidth: 800, screenHeight: 400 } : wire });
      } }) }, observeSdkPlugin({ maxSnapshots: 1 }),
    ]);
    hosts.push(runtime); await runtime.start();
    const service = runtime.service(observations)!;
    const first = await service.capture();
    expect(first.screen).toMatchObject({ width: 800, height: 400 });
    first.nodes.length = 0;
    expect(service.get(first.id).nodes).toHaveLength(2);
    const second = await service.capture({ mode: 'minimal' });
    expect(second.id).not.toBe(first.id);
    expect(service.list()).toHaveLength(1);
    expect(() => service.get(first.id)).toThrow('evicted');
    await runtime.setEnabled('sdk-fixture', false);
    expect(runtime.snapshot().plugins[1]).toMatchObject({ state: 'blocked', resources: [] });
    expect(() => service.list()).toThrow('Stale service');
    await runtime.setEnabled('sdk-fixture', true);
    expect(runtime.service(observations)!.list()).toEqual([]);
  });
  it('does not retain oversized or cancelled captures', async () => {
    const runtime = new Runtime('budget', [
      { id: 'sdk-fixture', title: '', description: '', requires: [], provides: [sdkConnection], load: async () => ({ activate(ctx) {
        ctx.provide(sdkConnection, { describe: () => ({ sessionId: 'fixture-session', identity: info, connected: true, pending: 0 }), read: async method => method === 'getDeviceInfo' ? info : wire });
      } }) }, observeSdkPlugin({ maxBytes: 100 }),
    ]);
    hosts.push(runtime); await runtime.start();
    const service = runtime.service(observations)!;
    await expect(service.capture()).rejects.toMatchObject({ code: 'E_CAPTURE_LIMIT' });
    await expect(service.capture({ signal: AbortSignal.abort() })).rejects.toMatchObject({ code: 'E_CANCELLED' });
    expect(service.list()).toEqual([]);
  });
});
