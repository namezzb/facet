import type { ServiceRef } from '../runtime/contracts.js';

export interface PluginSurface {
  pluginId: string;
  panel?: { entry: string; tabLabel: string; icon?: string; actions: string[] };
  overlay?: { provider: string; label: string; defaultActive: boolean };
}
export interface PluginHostResources {
  surfaces(): Promise<PluginSurface[]>;
  storageGet(pluginId: string, key: string): Promise<unknown>;
  storageSet(pluginId: string, key: string, value: unknown, expected?: unknown): Promise<{ updated: boolean }>;
  storageDelete(pluginId: string, key: string): Promise<void>;
  secretStatus(pluginId: string, key: string): Promise<{ isSet: boolean; source: 'mounted' | 'keychain' | 'none'; readOnly: boolean }>;
  secretGet(pluginId: string, key: string): Promise<string | null>;
  secretSet(pluginId: string, key: string, value: string): Promise<void>;
  secretDelete(pluginId: string, key: string): Promise<void>;
  fetch(pluginId: string, request: { url: string; method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'; headers?: Record<string, string>; body?: string; timeoutMs?: number }): Promise<{ status: number; headers: Record<string, string>; body: string; truncated: false }>;
}
export const pluginHostResources: ServiceRef<PluginHostResources> = { name: 'facet.plugin-host-resources' };
