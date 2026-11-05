import { expect, it } from 'vitest';
import { Runtime } from '../src/runtime/host.js';
import { toolCatalog } from '../src/contracts/tools.js';
import { toolCatalogPlugin } from '../src/plugins/tools/catalog.js';

it('validates once, cancels pending work and removes registrations with their owning plugin', async () => {
  const runtime = new Runtime('tools-boundary', [toolCatalogPlugin(), {
    id: 'test.provider', title: '', description: '', provides: [], requires: [toolCatalog],
    load: async () => ({ activate(ctx) {
      ctx.use(toolCatalog).register([{
        name: 'wait_for_abort', description: '', inputSchema: { type: 'object', properties: {}, additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
        run: (_, signal) => new Promise((_, reject) => signal.addEventListener('abort', () => reject(signal.reason), { once: true })),
      }], ctx.signal);
    } }),
  }]);
  try {
    await runtime.start(); const tools = runtime.service(toolCatalog)!;
    expect(await tools.invoke('wait_for_abort', { invalid: true })).toMatchObject({ ok: false, error: { code: 'E_TOOL_ARGS' } });
    const cancel = new AbortController(); const call = tools.invoke('wait_for_abort', {}, { signal: cancel.signal });
    cancel.abort(); expect(await call).toMatchObject({ ok: false, error: { code: 'E_CANCELLED' } });
    const pending = tools.invoke('wait_for_abort');
    await runtime.setEnabled('test.provider', false);
    expect(await pending).toMatchObject({ ok: false, error: { code: 'E_CANCELLED' } });
    expect(tools.list()).toEqual([]);
    await runtime.setEnabled('test.provider', true); expect(tools.list()).toHaveLength(1);
  } finally { await runtime.stop(); }
});
