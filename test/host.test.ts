import { afterEach, describe, expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import type { PluginDefinition, ServiceRef } from '../src/runtime/contracts.js';
import { profile } from '../src/profiles.js';
import { clock, message } from '../src/plugins/example-contracts.js';

const runtimes: Runtime[] = [];
afterEach(async () => { for (const runtime of runtimes.splice(0)) await runtime.stop(); });
function host(definitions: PluginDefinition[]) {
  const runtime = new Runtime('test', definitions); runtimes.push(runtime); return runtime;
}
function plugin(id: string, overrides: Partial<PluginDefinition> = {}): PluginDefinition {
  return { id, title: id, description: '', requires: [], provides: [], load: async () => ({ activate() {} }), ...overrides };
}
function examples(): PluginDefinition[] {
  return profile('inspector', { port:0, instanceId:'test', shutdownToken:'test', onReady() {}, onStop() {}, readExample() {} }).slice(0,2);
}

describe('plugin runtime boundary', () => {
  it('starts an empty profile without product plugins', async () => {
    const runtime = host([]); await runtime.start();
    expect(runtime.snapshot()).toMatchObject({ ready:true, plugins:[] });
  });
  it('stops the consumer on dependency removal, releases the timer and resumes with new instances', async () => {
    const runtime = host(examples()); await runtime.start();
    const old = runtime.service(message)!;
    const oldMethod = old.read;
    expect(old.read().text).toBe('插件调用已连通');
    await runtime.setEnabled('example.clock', false);
    expect(runtime.service(clock)).toBeUndefined();
    expect(runtime.snapshot().plugins[0]).toMatchObject({ state:'disabled', resources:[] });
    expect(runtime.snapshot().plugins[1]).toMatchObject({ state:'blocked', missing:['example.clock'] });
    expect(() => oldMethod()).toThrow('Stale service');
    await runtime.setEnabled('example.clock', true);
    expect(runtime.snapshot().plugins.every(p => p.state === 'active')).toBe(true);
    expect(runtime.snapshot().plugins[1]?.generation).toBe(2);
    expect(runtime.service(message)!.read().ticks).toBe(0);
    expect(() => old.read()).toThrow('Stale service');
  });
  it('keeps an explicitly disabled consumer disabled across provider restart', async () => {
    const runtime = host(examples()); await runtime.start();
    await runtime.setEnabled('example.message', false);
    await runtime.setEnabled('example.clock', false);
    await runtime.setEnabled('example.clock', true);
    expect(runtime.snapshot().plugins[1]?.state).toBe('disabled');
  });
  it('invalidates a consumer-held dependency even while its provider stays active', async () => {
    let captured: (() => unknown) | undefined;
    const definitions=examples();
    definitions[1]=plugin('consumer',{requires:[clock],load:async()=>({activate(ctx){captured=ctx.use(clock).read;}})});
    const runtime=host(definitions);await runtime.start();
    expect(captured!()).toBeDefined();
    await runtime.setEnabled('consumer',false);
    expect(runtime.service(clock)!.read()).toBeDefined();
    expect(()=>captured!()).toThrow('Stale service');
  });
  it('awaits async cleanup before declaring a plugin disabled', async () => {
    let released = false;
    const runtime = host([plugin('resource', { load:async () => ({ activate(ctx) {
      ctx.effect('handle', () => async () => { await new Promise(resolve => setTimeout(resolve, 15)); released=true; });
    } }) })]);
    await runtime.start(); await runtime.setEnabled('resource', false);
    expect(released).toBe(true); expect(runtime.snapshot().plugins[0]?.resources).toEqual([]);
  });
  it('rolls back partially initialized resources on failure', async () => {
    let released = false;
    const runtime = host([plugin('bad', { load:async () => ({ activate(ctx) {
      ctx.effect('partial', () => () => { released = true; }); throw new Error('init failed');
    } }) })]);
    await expect(runtime.start()).rejects.toThrow('init failed');
    expect(released).toBe(true); expect(runtime.snapshot().plugins[0]?.resources).toEqual([]);
  });
  it('reports a missing dependency instead of a ready profile', async () => {
    const runtime = host([plugin('consumer', {requires:[{name:'missing'}]})]);
    await expect(runtime.start()).rejects.toThrow('consumer requires missing');
  });
  it('rejects conflicting providers and dependency cycles before loading code', () => {
    const a: ServiceRef = {name:'a'}, b: ServiceRef = {name:'b'};
    expect(() => host([plugin('one',{provides:[a]}),plugin('two',{provides:[a]})])).toThrow('Duplicate provider');
    expect(() => host([plugin('one',{provides:[a],requires:[b]}),plugin('two',{provides:[b],requires:[a]})])).toThrow('Dependency cycle');
  });
  it('rejects undeclared dependencies and advertised but absent services', async () => {
    const runtime = host([plugin('liar',{provides:[{name:'missing'}]})]);
    await expect(runtime.start()).rejects.toThrow('Declared service not provided');
    const other = host([plugin('sneak',{load:async () => ({activate(ctx) { ctx.use({name:'unknown'}); }})})]);
    await expect(other.start()).rejects.toThrow('Undeclared dependency');
  });
  it('serializes rapid mutations and rejects changes after shutdown', async () => {
    const runtime = host(examples()); await runtime.start();
    await Promise.all([runtime.setEnabled('example.clock',false),runtime.setEnabled('example.clock',true)]);
    expect(runtime.snapshot().ready).toBe(true);
    await runtime.stop();
    await expect(runtime.setEnabled('example.clock',true)).rejects.toThrow('stopping');
    expect(runtime.snapshot().plugins.every(p => p.resources.length===0)).toBe(true);
  });
});
