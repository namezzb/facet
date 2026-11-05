import { Context, FiberState, type Fiber } from 'cordis';
import { runtimeControl, type PluginContext, type PluginDefinition, type RuntimeSnapshot, type ServiceRef } from './contracts.js';

interface RecordState {
  definition: PluginDefinition;
  enabled: boolean;
  generation: number;
  fiber?: Fiber;
  error: string | null;
  resources: Set<string>;
  tasks: Set<{ label: string; promise: Promise<unknown> }>;
  taskControllers: Set<AbortController>;
}

const states: Record<number, string> = {
  [FiberState.PENDING]: 'blocked', [FiberState.LOADING]: 'starting',
  [FiberState.ACTIVE]: 'active', [FiberState.FAILED]: 'failed',
  [FiberState.DISPOSED]: 'stopped', [FiberState.UNLOADING]: 'stopping',
};

/** Cordis owns the dependency graph and lifecycle. This adapter owns the public ABI. */
export class Runtime {
  private readonly root = new Context();
  private readonly records = new Map<string, RecordState>();
  private readonly events: RuntimeSnapshot['events'] = [];
  private queue: Promise<void> = Promise.resolve();
  private stopping = false;

  constructor(private readonly profile: string, definitions: readonly PluginDefinition[]) {
    const providers = new Map<string, string>([[runtimeControl.name, 'runtime']]);
    for (const definition of definitions) {
      if (this.records.has(definition.id)) throw new Error(`Duplicate plugin: ${definition.id}`);
      for (const ref of definition.provides) {
        if (providers.has(ref.name)) throw new Error(`Duplicate provider: ${ref.name}`);
        providers.set(ref.name, definition.id);
      }
      this.records.set(definition.id, { definition, enabled: false, generation: 0, error: null, resources: new Set(), tasks: new Set(), taskControllers: new Set() });
    }
    const visit = (id: string, path: string[]) => {
      if (path.includes(id)) throw new Error(`Dependency cycle: ${[...path, id].join(' → ')}`);
      for (const ref of this.records.get(id)?.definition.requires ?? []) {
        const provider = providers.get(ref.name);
        if (provider && provider !== 'runtime') visit(provider, [...path, id]);
      }
    };
    for (const id of this.records.keys()) visit(id, []);
    this.root.provide(runtimeControl.name, {
      snapshot: () => this.snapshot(),
      setEnabled: (id: string, enabled: boolean) => this.setEnabled(id, enabled),
    });
    this.root.on('internal/status', (fiber) => {
      if (this.records.has(fiber.name)) this.log(fiber.name, states[fiber.state] ?? 'unknown');
    });
  }

  private log(plugin: string, message: string): void {
    this.events.push({ at: new Date().toISOString(), plugin, message });
    if (this.events.length > 100) this.events.shift();
  }

  private context(ctx: Context, record: RecordState, provided: Set<string>): PluginContext {
    const abort = new AbortController();
    const generation = ++record.generation;
    ctx.effect(() => () => abort.abort(), 'invocation lifetime');
    // Unload order: plugin effects (LIFO) release their resources, then this drain aborts
    // in-flight tasks and waits for them to settle before the fiber is declared stopped.
    ctx.effect(() => async () => {
      for (const controller of record.taskControllers) controller.abort();
      await Promise.allSettled([...record.tasks].map(task => task.promise));
    }, 'in-flight tasks');
    const valid = (setup = false) => {
      if (abort.signal.aborted || generation !== record.generation
        || (ctx.fiber.state !== FiberState.ACTIVE && !(setup && ctx.fiber.state === FiberState.LOADING))) {
        throw new Error(`Stale service: ${record.definition.id}@${generation}`);
      }
    };
    const guard = <T extends object>(value: T, check: () => void): T => new Proxy(value, {
      get(target, property) {
        const member = Reflect.get(target, property, target);
        if (typeof property === 'symbol' || !Object.hasOwn(target, property)) return member;
        if (typeof member === 'function') return (...args: unknown[]) => { check(); return Reflect.apply(member, target, args); };
        check();
        return member;
      },
    });
    return {
      signal: abort.signal,
      use: <T extends object>(ref: ServiceRef<T>) => {
        valid(true);
        if (!record.definition.requires.some(item => item.name === ref.name)) throw new Error(`Undeclared dependency: ${ref.name}`);
        const service = ctx.get(ref.name, true) as T | undefined;
        if (!service) throw new Error(`Missing service: ${ref.name}`);
        return guard(service, () => valid(true));
      },
      provide: <T extends object>(ref: ServiceRef<T>, value: T) => {
        valid(true);
        if (!record.definition.provides.some(item => item.name === ref.name)) throw new Error(`Undeclared service: ${ref.name}`);
        if ((Object.getPrototypeOf(value) !== Object.prototype && Object.getPrototypeOf(value) !== null)
          || Object.values(value).some(member => typeof member !== 'function')) throw new Error('Services must be flat method objects');
        // Consumers never receive an unguarded implementation object or a stale bound method.
        ctx.provide(ref.name, guard(value, () => valid()));
        provided.add(ref.name);
      },
      effect: (label, setup) => {
        valid(true);
        if (record.resources.has(label)) throw new Error(`Duplicate resource label: ${label}`);
        ctx.effect(() => {
          const cleanup = setup();
          record.resources.add(label);
          return async () => {
            try {
              await cleanup();
              record.resources.delete(label);
              this.log(record.definition.id, `released: ${label}`);
            } catch (error) {
              record.error = `Cleanup failed (${label}): ${String(error)}`;
              this.log(record.definition.id, record.error);
              throw error;
            }
          };
        }, label);
      },
      log: message => this.log(record.definition.id, message),
      task: <T>(label: string, body: (signal: AbortSignal) => Promise<T>): Promise<T> => {
        valid(true);
        if (typeof label !== 'string' || !label) throw new Error('Task label must be a non-empty string');
        const controller = new AbortController();
        const onAbort = () => controller.abort();
        abort.signal.addEventListener('abort', onAbort, { once: true });
        record.taskControllers.add(controller);
        const entry: { label: string; promise: Promise<unknown> } = { label, promise: Promise.resolve() };
        entry.promise = (async () => {
          try { return await body(controller.signal); }
          finally {
            abort.signal.removeEventListener('abort', onAbort);
            record.taskControllers.delete(controller);
            record.tasks.delete(entry);
            this.log(record.definition.id, `task settled: ${label}`);
          }
        })();
        record.tasks.add(entry);
        return entry.promise as Promise<T>;
      },
    };
  }

  async start(): Promise<void> {
    try {
      for (const record of this.records.values()) await this.setEnabled(record.definition.id, true);
      const blocked = this.snapshot().plugins.filter(plugin => plugin.state !== 'active');
      if (blocked.length) throw new Error(`Profile not ready: ${blocked.map(p => `${p.id} requires ${p.missing.join(', ')}`).join('; ')}`);
    } catch (error) {
      await this.stop();
      throw error;
    }
  }

  setEnabled(id: string, enabled: boolean): Promise<void> {
    const operation = this.queue.then(async () => {
      if (this.stopping) throw new Error('Runtime is stopping');
      const record = this.records.get(id);
      if (!record) throw new Error(`Unknown plugin: ${id}`);
      if (!enabled && record.definition.pinned) throw new Error('The active profile pins this plugin');
      if (record.enabled === enabled) return;
      if (enabled && (record.resources.size || record.tasks.size)) throw new Error('Previous resources or tasks have not been released');
      record.error = null;
      if (!enabled) {
        await record.fiber?.dispose();
        record.enabled = false;
        if (record.error) throw new Error(record.error);
      } else {
        record.enabled = true;
        try {
          const module = await record.definition.load();
          record.fiber = this.root.plugin({
            name: record.definition.id,
            inject: record.definition.requires.map(ref => ref.name),
            apply: async (ctx: Context) => {
              try {
                const provided = new Set<string>();
                await module.activate(this.context(ctx, record, provided));
                for (const ref of record.definition.provides) {
                  if (!provided.has(ref.name)) throw new Error(`Declared service not provided: ${ref.name}`);
                }
              } catch (error) {
                record.error = String(error);
                throw error;
              }
            },
          });
          await record.fiber.await();
        } catch (error) {
          record.error = String(error);
          throw error;
        }
      }
      await Promise.all([...this.records.values()].map(item => item.fiber?.await()));
    });
    this.queue = operation.catch(() => {});
    return operation;
  }

  service<T extends object>(ref: ServiceRef<T>): T | undefined {
    return this.root.get(ref.name, true) as T | undefined;
  }

  snapshot(): RuntimeSnapshot {
    const plugins = [...this.records.values()].map(record => ({
      id: record.definition.id, title: record.definition.title, description: record.definition.description,
      enabled: record.enabled, pinned: !!record.definition.pinned,
      state: record.error ? 'failed' : !record.enabled ? 'disabled' : record.fiber ? states[record.fiber.state] ?? 'unknown' : 'starting',
      generation: record.generation,
      provides: record.definition.provides.map(ref => ref.name),
      requires: record.definition.requires.map(ref => ref.name),
      missing: record.definition.requires.filter(ref => !this.root.get(ref.name, true)).map(ref => ref.name),
      resources: [...record.resources], inFlight: [...record.tasks].map(task => task.label), error: record.error,
    }));
    return { profile: this.profile, ready: !this.stopping && plugins.every(p => !p.enabled || p.state === 'active'), plugins, events: [...this.events] };
  }

  async stop(): Promise<void> {
    this.stopping = true;
    await this.queue;
    await this.root.fiber.dispose();
    for (const record of this.records.values()) record.enabled = false;
    const failures = [...this.records.values()].filter(record => record.resources.size);
    if (failures.length) throw new Error(`Unreleased resources: ${failures.map(record => record.definition.id).join(', ')}`);
  }
}
