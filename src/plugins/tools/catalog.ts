import { randomUUID } from 'node:crypto';
import type { ValidateFunction } from 'ajv';
import { FacetError } from '../../contracts/errors.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

// Adapted from the former PluginToolRegistry: one catalog for every entry surface.
// Registrations use exact names and reject collisions instead of normalizing distinct IDs together.
export function toolCatalogPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools', title: '工具目录', description: '统一工具契约、校验、调用结果与取消入口。', provides: [toolCatalog], requires: [],
    load: async () => { const { Ajv } = await import('ajv'); return { activate(ctx) {
      const ajv = new Ajv({ allErrors: false, strict: false });
      const entries = new Map<string, { token: string; tool: ToolDefinition; validate: ValidateFunction; controller: AbortController; dispose(): void }>();
      const pending = new Set<Promise<unknown>>();
      ctx.effect('registered tools and calls', () => async () => {
        for (const entry of [...entries.values()]) entry.dispose();
        entries.clear(); await Promise.allSettled([...pending]);
      });
      ctx.provide(toolCatalog, {
        register(definitions, lifetime) {
          lifetime.throwIfAborted();
          const names = definitions.map(t => t.name);
          if (new Set(names).size !== names.length || names.some(n => !/^[a-z][a-z0-9_]{0,127}$/.test(n) || entries.has(n))) throw new FacetError('E_TOOL_DUPLICATE', 'Invalid or duplicate tool name');
          const token = randomUUID();
          const dispose = () => {
            lifetime.removeEventListener('abort', dispose);
            for (const [name, entry] of entries) if (entry.token === token) { entry.controller.abort(); entries.delete(name); }
          };
          const compiled = definitions.map(tool => ({ token, tool, validate: ajv.compile(tool.inputSchema), controller: new AbortController(), dispose }));
          for (const entry of compiled) entries.set(entry.tool.name, entry);
          lifetime.addEventListener('abort', dispose, { once: true });
          return token;
        },
        unregister(token) { for (const entry of entries.values()) if (entry.token === token) { entry.dispose(); break; } },
        list: () => [...entries.values()].map(({ tool: { run: _, ...spec } }) => structuredClone(spec)),
        invoke(name, input = {}, options = {}) {
          const callId = randomUUID();
          const task = (async () => {
            try {
              if (pending.size >= 32) throw new FacetError('E_TOOL_BUSY', 'At most 32 calls may be in flight');
              const entry = entries.get(name);
              if (!entry) throw new FacetError('E_TOOL_UNAVAILABLE', `Tool is not active: ${name}`);
              if (!entry.validate(input)) throw new FacetError('E_TOOL_ARGS', ajv.errorsText(entry.validate.errors));
              const timeoutMs = options.timeoutMs ?? 30000;
              if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_TOOL_ARGS', 'timeoutMs must be 1..120000');
              const signal = AbortSignal.any([ctx.signal, entry.controller.signal, AbortSignal.timeout(timeoutMs), ...(options.signal ? [options.signal] : [])]);
              signal.throwIfAborted();
              const data = await entry.tool.run(structuredClone(input), signal);
              return { ok: true as const, callId, data };
            } catch (error) {
              const e = error as { code?: string; name?: string; message?: string; details?: unknown };
              return { ok: false as const, callId, error: {
                code: typeof e.code === 'string' ? e.code : e.name === 'AbortError' ? 'E_CANCELLED' : e.name === 'TimeoutError' ? 'E_TIMEOUT' : 'E_TOOL_FAILED',
                message: e.message ?? String(error), ...(e.details !== undefined ? { details: e.details } : {}),
              } };
            }
          })();
          pending.add(task); void task.then(() => pending.delete(task), () => pending.delete(task));
          return task;
        },
      });
    } }; },
  };
}
