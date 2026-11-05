export interface ServiceRef<T extends object = object> {
  /** Services are flat method objects. Return values are data, not nested service handles. */
  readonly name: string;
  readonly type?: T;
}

export interface PluginContext {
  readonly signal: AbortSignal;
  use<T extends object>(ref: ServiceRef<T>): T;
  provide<T extends object>(ref: ServiceRef<T>, value: T): void;
  effect(label: string, setup: () => () => void | Promise<void>): void;
  /**
   * Register in-flight work. Unload aborts the signal, stops accepting new tasks,
   * and waits for registered tasks to settle before the plugin is declared stopped.
   * Task failure propagates to the caller only; it never blocks unload.
   */
  task<T>(label: string, body: (signal: AbortSignal) => Promise<T>): Promise<T>;
  /**
   * Unified call envelope for cross-plugin service invocations: every call gets an
   * identity (callId) and is recorded in the runtime event log (bounded). Result and
   * error semantics stay exactly as a direct method call. `timeoutMs` bounds waiting
   * only (Promise.race); it cannot abort work inside the service — services that
   * honor cancellation accept it via their own options. The method must be an own
   * function member of the declared service; non-methods are rejected at runtime.
   */
  call<T extends object>(ref: ServiceRef<T>, method: string, args: unknown[], options?: { timeoutMs?: number }): unknown;
  log(message: string): void;
}

export interface PluginDefinition {
  id: string;
  title: string;
  description: string;
  provides: readonly ServiceRef[];
  requires: readonly ServiceRef[];
  /** A profile may pin its own control interface; this does not make it kernel code. */
  pinned?: boolean;
  load(): Promise<{ activate(context: PluginContext): void | Promise<void> }>;
}

export interface RuntimeSnapshot {
  profile: string;
  ready: boolean;
  plugins: Array<{
    id: string;
    title: string;
    description: string;
    enabled: boolean;
    pinned: boolean;
    state: string;
    generation: number;
    provides: string[];
    requires: string[];
    missing: string[];
    resources: string[];
    /** Labels of in-flight tasks; answers "what work has not drained yet". */
    inFlight: string[];
    error: string | null;
  }>;
  events: Array<{ at: string; plugin: string; message: string }>;
}

export interface RuntimeControl {
  snapshot(): RuntimeSnapshot;
  setEnabled(id: string, enabled: boolean): Promise<void>;
  /** Mount a plugin definition at runtime (queued like setEnabled). Trusted-plugin API. */
  mount(definition: PluginDefinition): Promise<void>;
}

export const runtimeControl: ServiceRef<RuntimeControl> = { name: 'facet.runtime.control' };
