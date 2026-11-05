import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest } from '../transport/MessageTypes';
import { FacetBuiltinPlugin, allBuiltinPlugins, normalizeBuiltinPlugins } from './BuiltinPlugin';

export class NativeRequestRoute {
  method: string;
  invoke: ((request: WsRequest, rawText: string) => Promise<string>) | null;
  constructor(method: string, invoke: ((request: WsRequest, rawText: string) => Promise<string>) | null = null) {
    this.method = method;
    this.invoke = invoke;
  }
}

export class NativeRequestPlugin {
  id: FacetBuiltinPlugin;
  routes: NativeRequestRoute[];
  constructor(id: FacetBuiltinPlugin, routes: NativeRequestRoute[]) { this.id = id; this.routes = routes; }
}

interface NativePluginInfo { id: string; enabled: boolean; lifecycle: string; methods: string[]; }
interface NativePluginList { plugins: NativePluginInfo[]; }

export class NativeRequestPlugins {
  private enabled: FacetBuiltinPlugin[];
  private owners: Map<string, FacetBuiltinPlugin> = new Map<string, FacetBuiltinPlugin>();
  private routes: Map<string, NativeRequestRoute> = new Map<string, NativeRequestRoute>();

  constructor(selected: FacetBuiltinPlugin[], plugins: NativeRequestPlugin[]) {
    this.enabled = normalizeBuiltinPlugins(selected);
    this.owners.set('getBuiltinPlugins', FacetBuiltinPlugin.IDENTITY);
    for (const plugin of plugins) {
      for (const route of plugin.routes) {
        if (this.owners.has(route.method)) throw new Error(`Duplicate native method: ${route.method}`);
        this.owners.set(route.method, plugin.id);
        if (this.enabled.indexOf(plugin.id) >= 0) this.routes.set(route.method, route);
      }
    }
  }

  rejection(request: WsRequest): string | null {
    const owner = this.owners.get(request.method);
    if (owner !== undefined && this.enabled.indexOf(owner) < 0) {
      return MessageCodec.encodeError(request.tag, 'E_PLUGIN_DISABLED', `Native plugin ${owner} is disabled`);
    }
    return null;
  }

  async dispatch(request: WsRequest, rawText: string): Promise<string> {
    const rejection = this.rejection(request);
    if (rejection !== null) return rejection;
    if (request.method === 'getBuiltinPlugins') {
      const rows: NativePluginInfo[] = [];
      for (const id of allBuiltinPlugins()) {
        const methods: string[] = [];
        this.owners.forEach((owner: FacetBuiltinPlugin, method: string): void => { if (owner === id) methods.push(method); });
        const row: NativePluginInfo = { id: id, enabled: this.enabled.indexOf(id) >= 0, lifecycle: 'app-restart', methods: methods.sort() };
        rows.push(row);
      }
      const result: NativePluginList = { plugins: rows };
      return MessageCodec.encodeResponse(request.tag, result);
    }
    const route = this.routes.get(request.method);
    if (route?.invoke) return await route.invoke(request, rawText);
    return MessageCodec.encodeError(request.tag, 'E_UNKNOWN_METHOD', `unknown method: ${request.method}`);
  }
}
