export enum FacetBuiltinPlugin {
  IDENTITY = 'identity', CAPTURE = 'capture', INPUT = 'input', INSPECT = 'inspect',
  EVENTS = 'events', DEBUG = 'debug', EXTENSIONS = 'extensions', MEDIA = 'media', WEBVIEW = 'webview',
}

export function allBuiltinPlugins(): FacetBuiltinPlugin[] {
  return [FacetBuiltinPlugin.IDENTITY, FacetBuiltinPlugin.CAPTURE, FacetBuiltinPlugin.INPUT,
    FacetBuiltinPlugin.INSPECT, FacetBuiltinPlugin.EVENTS, FacetBuiltinPlugin.DEBUG,
    FacetBuiltinPlugin.EXTENSIONS, FacetBuiltinPlugin.MEDIA, FacetBuiltinPlugin.WEBVIEW];
}

export function normalizeBuiltinPlugins(selected: FacetBuiltinPlugin[]): FacetBuiltinPlugin[] {
  const allowed = allBuiltinPlugins();
  for (const id of selected) {
    if (allowed.indexOf(id) < 0) throw new Error(`Unknown native plugin: ${id}`);
  }
  return allowed.filter((id: FacetBuiltinPlugin): boolean => id === FacetBuiltinPlugin.IDENTITY || selected.indexOf(id) >= 0);
}
