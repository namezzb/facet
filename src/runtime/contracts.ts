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
    error: string | null;
  }>;
  events: Array<{ at: string; plugin: string; message: string }>;
}

export interface RuntimeControl {
  snapshot(): RuntimeSnapshot;
  setEnabled(id: string, enabled: boolean): Promise<void>;
}

export const runtimeControl: ServiceRef<RuntimeControl> = { name: 'facet.runtime.control' };
